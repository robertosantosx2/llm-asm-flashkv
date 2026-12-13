# Model-neutral inference-state object architecture v1

Status: design proposal only. This document defines an extensible boundary for future model adapters. It does not change the v1 record, allocation-ledger, or manifest formats, and it does not implement a codec, session manager, runtime capture, park/restore, or inference integration.

## 1. Design goal

Keep the storage and recovery core independent of model architecture while allowing model-specific adapters to describe every piece of state required to resume inference.

The first production-shaped adapter remains Qwen3 FAST_Q8=1. Qwen4 is a future adapter family, not a compatibility mode of the Qwen3 adapter.

The key rule is:

**A session is a versioned set of typed state objects, not necessarily a pair of K/V tensors.**

## 2. Layer boundaries

### 2.1 Storage core (model-neutral)

The core owns:

- 4096-byte records and their current v1 integrity/commit rules;
- append-only physical slot and generation reservation;
- writer exclusion, journals, and transaction ordering;
- manifest publication/loading and read-only recovery;
- bounded byte streams and staging-buffer reconstruction.

The core must not interpret attention, recurrent state, tensor semantics, model layer numbering, quantization scales, or sampling algorithms.

### 2.2 Adapter contract (model-specific)

An adapter owns:

- runtime state discovery and supported-layout validation;
- enumeration of the complete state required for a resumable inference boundary;
- conversion between runtime representation and canonical object bytes;
- per-object descriptors and exact byte counts;
- validation and reconstruction into caller-owned staging memory;
- runtime-specific quiescence and final publication hooks.

Adapters must fail closed on unknown model revisions, layouts, dtypes, quantization modes, or unsupported state components. No adapter may silently reinterpret another adapter's bytes.

### 2.3 Session coordinator (model-neutral orchestration)

The coordinator owns the transaction lifecycle and object iteration, but delegates interpretation to the selected adapter. It must not contain Qwen3- or Qwen4-specific tensor offsets.

## 3. Typed state-object descriptor

The proposed logical descriptor is versioned independently from the 4096-byte record header. Each object descriptor must identify at least:

| Field | Meaning |
|---|---|
| descriptor version | Descriptor ABI/version |
| object type | KV tensor, recurrent state, quantization metadata, auxiliary runtime state, or session metadata |
| object ID | Stable unique ID within the session generation |
| layer / component index | Model-defined owner; explicit sentinel for non-layer objects |
| tensor index / role | K, V, recurrent matrix/state, scale, or other adapter-defined role |
| shape | Checked dimensions; scalar/non-tensor objects use an explicit encoding |
| representation | Canonical dtype/encoding and, where needed, runtime storage format |
| byte length | Exact canonical byte count |
| logical stream range | First logical block and block count, or an equivalent explicit mapping |
| flags | Required/optional and adapter-defined semantics, with reserved bits zero |
| integrity binding | Digest/checksum binding supplied by the future manifest version |

Descriptors are metadata, not executable instructions. Parsing is bounded, versioned, overflow-checked, and rejects duplicate IDs, overlapping ranges, gaps in required object coverage, unknown required object types, nonzero reserved fields, and inconsistent aggregate lengths.

The exact binary ABI is intentionally not frozen here. It must be specified alongside the first implementation and golden vectors.

## 4. Canonical object stream

Each object is serialized independently into canonical bytes. The storage layer may split those bytes across existing 3968-byte record payloads.

Required properties:

- Object order is deterministic and defined by the adapter.
- Object boundaries and valid byte lengths are explicit; record padding is never part of an object's logical byte stream.
- K and V remain distinct objects even if an adapter emits them consecutively.
- Quantization scales/zero-points and other interpretation metadata are first-class objects or are unambiguously bound by the descriptor.
- A runtime-specific compressed representation is never labelled as generic FP32 or generic KV.
- Every required state component is represented exactly once for a given snapshot generation.

This preserves the existing record framing as a byte transport. It does not imply that the current KV-only manifest v1 can describe arbitrary object sets.

## 5. Manifest compatibility and versioning

Manifest v1 remains the compatibility format for the current Qwen3 KV-only path. Its KV-specific fields must not be overloaded to smuggle recurrent state or auxiliary objects into the format.

A future multi-object session format requires a new manifest version (provisionally v2) that binds:

- session and generation identity;
- model and tokenizer identity/fingerprint;
- adapter ID and adapter ABI version;
- architecture/configuration fingerprint;
- the complete ordered object-descriptor inventory;
- total canonical object bytes and total record inventory;
- per-object integrity binding (or a cryptographic digest over the canonical descriptor/object inventory);
- session metadata envelope version and exact metadata bytes/digest.

The manifest remains the commit point and is published last, after all records and metadata sidecars have been written, synced, read back, and validated. Recovery must reject incomplete or mixed-version object inventories. A v1 reader must never interpret v2 data as v1.

The exact digest algorithm and binary manifest-v2 layout remain open design decisions. CRC-32C continues to provide record-level accidental-corruption detection; it must not be described as a cryptographic authenticity mechanism.

## 6. Qwen3 reference adapter

The initial adapter is deliberately narrow:

- Model family: audited Qwen3 runtime revision.
- Build/layout gate: FAST_Q8=1 only.
- Runtime K and V: separate FP32 arrays.
- Physical layout: [layer][kv_head][position][head_dim].
- Canonical objects: K and V, each containing only valid positions.
- Canonical ordering: K object followed by V object, with exact byte preservation.
- Session metadata: position, context, chat/generation options, model/tokenizer identity, and exact PRNG state as defined by the Qwen3 session metadata contract.

FAST_Q8=0 and any un-audited runtime/layout revision must fail closed. The existing tensor pack/unpack routines remain a Qwen3 adapter implementation; they are not promoted to generic tensor APIs until a genuinely shared ABI is proven.

## 7. Qwen4 adapter requirements (future work)

Qwen4 must be audited per model configuration and runtime implementation. Model name alone is not a compatibility key.

For hybrid architectures that combine full/sparse attention with recurrent Gated DeltaNet components, a complete snapshot may need:

- K/V objects for attention layers that actually own a KV cache;
- recurrent state objects for every Gated DeltaNet layer/component;
- any required convolution, gating, normalization, or auxiliary state identified by source audit;
- exact quantization representation and scale/zero-point metadata;
- layer mapping and architecture/configuration fingerprint;
- session position, sampling options, and exact PRNG state.

Do not assume all Qwen4 models have the same layer map, cache geometry, recurrent state layout, or quantization mode. Qwen4-4B and Qwen4-35B-A3B require separate audits against the actual target runtime (including Strata where that is the execution engine).

A Qwen4 adapter is acceptable only after source-level identification of every mutable state component required at a safe inference boundary, byte-exact capture/restore tests for each object type, and post-restore inference-parity tests. KV-only persistence is not a complete Qwen4 session snapshot when recurrent state is present.

## 8. Snapshot and restore safety

Snapshot:

1. Reach an adapter-approved quiescent boundary; never capture during prefill, decode, transformer execution, or an in-flight worker operation.
2. Prove worker quiescence and prevent mutation for the complete capture window.
3. Enumerate and validate the complete required object set.
4. Serialize into canonical staging buffers; retain the live source state until the durable commit is known.
5. Write and sync object records and metadata; read back and validate all bytes and descriptors.
6. Publish the versioned manifest last.
7. Release or evict source state only after the commit outcome is unambiguous and the coordinator ownership contract permits it.

Restore:

1. Select and validate one complete manifest generation using read-only recovery.
2. Validate model, tokenizer, architecture, adapter ABI, object inventory, geometry, representations, and metadata before runtime mutation.
3. Allocate separate staging memory and reconstruct every required object there.
4. Validate object coverage, lengths, checksums, and adapter-specific invariants.
5. Establish runtime quiescence and publish all pointers/state as one adapter-defined atomic transition.
6. On any failure, discard staging and leave the live runtime state unchanged.

No partial restore may become visible to inference workers.

## 9. Implementation sequence

1. Preserve and finish the Qwen3 FAST_Q8=1 adapter and file-backed byte-roundtrip path.
2. Implement the Qwen3 session metadata codec/sidecar and validate its binding to the committed generation.
3. Implement a model-neutral object-descriptor parser/validator with synthetic objects; keep manifest v1 restricted to Qwen3 KV.
4. Specify and implement manifest v2 only when a second object type is ready to be persisted.
5. Implement the coordinator's staged snapshot/restore lifecycle against the Qwen3 adapter.
6. Audit Qwen4 runtime state and add its adapter as a separate implementation, reusing only the proven storage/coordinator interfaces.

## 10. Explicit non-goals

This proposal does not claim:

- a working resumable Qwen3 or Qwen4 session;
- live runtime integration, pointer discovery, worker coordination, or atomic publication;
- Qwen4 compatibility of the current Qwen3 codec;
- active-decode paging, lazy block fetch, sparse-KV skipping, or asynchronous I/O;
- physical SSD power-loss qualification or cryptographic authenticity.

These remain separate implementation and validation gates.
