NASM ?= nasm
LD ?= ld

# Keep tool output stable across developer and CI locales.
export LC_ALL := C
BUILD := build
MATH_TEST := tests/test_checked_math.asm
FILE_TEST := tests/test_file_backend.asm
RECORD_TEST := tests/test_block_record.asm
SLOT_TEST := tests/test_slotmap.asm
SLOT_CONCURRENCY_TEST := tests/test_slotmap_concurrency.asm
INDEX_TEST := tests/test_block_index.asm
REQUEST_TEST := tests/test_request_pool.asm
IO_FAULT_TEST := tests/test_io_faults.asm
COMMIT_FAULT_TEST := tests/test_commit_faults.asm
MANIFEST_TEST := tests/test_session_manifest.asm
MANIFEST_IO_TEST := tests/test_session_manifest_io.asm
RECOVERY_TEST := tests/test_restart_recovery.asm
ALLOC_TEST := tests/test_allocation_ledger.asm
ALLOC_TXN_TEST := tests/test_allocation_transaction.asm
QWEN_ADAPTER_TEST := tests/test_qwen3_adapter.asm
QWEN_STREAM_TEST := tests/test_qwen3_record_stream.asm
QWEN_ROUNDTRIP_TEST := tests/test_qwen3_stream_roundtrip.asm
QWEN_METADATA_TEST := tests/test_qwen3_session_metadata.asm
QWEN_METADATA_IO_TEST := tests/test_qwen3_metadata_sidecar.asm
QWEN_SESSION_COMMIT_TEST := tests/test_qwen3_session_commit.asm
MATH_OBJ := $(BUILD)/test_checked_math.o
FILE_OBJ := $(BUILD)/test_file_backend.o
RECORD_OBJ := $(BUILD)/test_block_record.o
SLOT_OBJ := $(BUILD)/test_slotmap.o
SLOT_CONCURRENCY_OBJ := $(BUILD)/test_slotmap_concurrency.o
INDEX_OBJ := $(BUILD)/test_block_index.o
REQUEST_OBJ := $(BUILD)/test_request_pool.o
IO_FAULT_OBJ := $(BUILD)/test_io_faults.o
COMMIT_FAULT_OBJ := $(BUILD)/test_commit_faults.o
MANIFEST_OBJ := $(BUILD)/test_session_manifest.o
MANIFEST_IO_OBJ := $(BUILD)/test_session_manifest_io.o
RECOVERY_OBJ := $(BUILD)/test_restart_recovery.o
ALLOC_OBJ := $(BUILD)/test_allocation_ledger.o
ALLOC_TXN_OBJ := $(BUILD)/test_allocation_transaction.o
ALLOC_TXN_MOD_OBJS := $(BUILD)/txn_file_backend.o $(BUILD)/txn_file_io.o $(BUILD)/txn_crc32c.o $(BUILD)/txn_block_record.o $(BUILD)/txn_record_store.o $(BUILD)/txn_slotmap.o $(BUILD)/txn_block_index.o $(BUILD)/txn_session_manifest.o $(BUILD)/txn_session_manifest_io.o $(BUILD)/txn_allocation_ledger.o $(BUILD)/txn_restart_recovery.o
MATH_BIN := $(BUILD)/test-checked-math
FILE_BIN := $(BUILD)/test-file-backend
RECORD_BIN := $(BUILD)/test-block-record
SLOT_BIN := $(BUILD)/test-slotmap
SLOT_CONCURRENCY_BIN := $(BUILD)/test-slotmap-concurrency
INDEX_BIN := $(BUILD)/test-block-index
REQUEST_BIN := $(BUILD)/test-request-pool
IO_FAULT_BIN := $(BUILD)/test-io-faults
COMMIT_FAULT_BIN := $(BUILD)/test-commit-faults
MANIFEST_BIN := $(BUILD)/test-session-manifest
MANIFEST_IO_BIN := $(BUILD)/test-session-manifest-io
RECOVERY_BIN := $(BUILD)/test-restart-recovery
ALLOC_BIN := $(BUILD)/test-allocation-ledger
ALLOC_TXN_BIN := $(BUILD)/test-allocation-transaction
QWEN_ADAPTER_OBJ := $(BUILD)/test_qwen3_adapter.o
QWEN_ADAPTER_BIN := $(BUILD)/test-qwen3-adapter
QWEN_STREAM_OBJ := $(BUILD)/test_qwen3_record_stream.o
QWEN_STREAM_BIN := $(BUILD)/test-qwen3-record-stream
QWEN_ROUNDTRIP_OBJ := $(BUILD)/test_qwen3_stream_roundtrip.o
QWEN_ROUNDTRIP_BIN := $(BUILD)/test-qwen3-stream-roundtrip
QWEN_METADATA_OBJ := $(BUILD)/test_qwen3_session_metadata.o
QWEN_METADATA_BIN := $(BUILD)/test-qwen3-session-metadata
QWEN_METADATA_IO_OBJ := $(BUILD)/test_qwen3_metadata_sidecar.o
QWEN_METADATA_IO_BIN := $(BUILD)/test-qwen3-metadata-sidecar
QWEN_SESSION_COMMIT_OBJ := $(BUILD)/test_qwen3_session_commit.o
QWEN_SESSION_COMMIT_BIN := $(BUILD)/test-qwen3-session-commit
QWEN_RECOVERY_META_TEST := tests/test_qwen3_recovery_metadata.asm
QWEN_RECOVERY_META_OBJ := $(BUILD)/test_qwen3_recovery_metadata.o
QWEN_RECOVERY_META_BIN := $(BUILD)/test-qwen3-recovery-metadata
QWEN_RECOVERY_MANAGER_TEST := tests/test_qwen3_recovery_candidate_gate.asm
QWEN_RECOVERY_MANAGER_OBJ := $(BUILD)/test_qwen3_recovery_candidate_gate.o
QWEN_RECOVERY_MANAGER_BIN := $(BUILD)/test-qwen3-recovery-candidate-gate
QWEN_RECOVERY_SCAN_TEST := tests/test_qwen3_recovery_scan_manager.asm
QWEN_RECOVERY_SCAN_OBJ := $(BUILD)/test_qwen3_recovery_scan_manager.o
QWEN_RECOVERY_SCAN_BIN := $(BUILD)/test-qwen3-recovery-scan-manager
QWEN_TENSOR_COVERAGE_TEST := tests/test_qwen3_recovery_tensor_coverage.asm
QWEN_TENSOR_COVERAGE_OBJ := $(BUILD)/test_qwen3_recovery_tensor_coverage.o
QWEN_TENSOR_COVERAGE_BIN := $(BUILD)/test-qwen3-recovery-tensor-coverage
QWEN_STAGED_RESTORE_TEST := tests/test_qwen3_staged_restore.asm
QWEN_STAGED_RESTORE_OBJ := $(BUILD)/test_qwen3_staged_restore.o
QWEN_STAGED_RESTORE_BIN := $(BUILD)/test-qwen3-staged-restore
QWEN_TENSOR_UNPACK_TEST := tests/test_qwen3_staged_tensor_unpack.asm
QWEN_TENSOR_UNPACK_OBJ := $(BUILD)/test_qwen3_staged_tensor_unpack.o
QWEN_TENSOR_UNPACK_BIN := $(BUILD)/test-qwen3-staged-tensor-unpack
QWEN_CAPTURE_TEST := tests/test_qwen3_capture_stream.asm
QWEN_CAPTURE_OBJ := $(BUILD)/test_qwen3_capture_stream.o
QWEN_CAPTURE_BIN := $(BUILD)/test-qwen3-capture-stream

.PHONY: all check clean inspect

all: $(MATH_BIN) $(FILE_BIN) $(RECORD_BIN) $(SLOT_BIN) $(SLOT_CONCURRENCY_BIN) $(INDEX_BIN) $(REQUEST_BIN) $(IO_FAULT_BIN) $(COMMIT_FAULT_BIN) $(MANIFEST_BIN) $(MANIFEST_IO_BIN) $(RECOVERY_BIN) $(ALLOC_BIN) $(ALLOC_TXN_BIN) $(QWEN_ADAPTER_BIN) $(QWEN_STREAM_BIN) $(QWEN_ROUNDTRIP_BIN) $(QWEN_METADATA_BIN) $(QWEN_METADATA_IO_BIN) $(QWEN_SESSION_COMMIT_BIN) $(QWEN_RECOVERY_META_BIN) $(QWEN_RECOVERY_MANAGER_BIN) $(QWEN_RECOVERY_SCAN_BIN) $(QWEN_TENSOR_COVERAGE_BIN) $(QWEN_STAGED_RESTORE_BIN) $(QWEN_TENSOR_UNPACK_BIN) $(QWEN_CAPTURE_BIN)

$(BUILD):
	mkdir -p $@

$(MATH_OBJ): $(MATH_TEST) asm/checked_math.asm asm/crc32c.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -o $@ $<

$(FILE_OBJ): $(FILE_TEST) asm/file_backend.asm asm/file_io.asm asm/block_record.asm asm/crc32c.asm asm/record_store.asm asm/slotmap.asm asm/block_index.asm asm/request_pool.asm asm/batch_dispatch.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -o $@ $<

$(RECORD_OBJ): $(RECORD_TEST) asm/block_record.asm asm/crc32c.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -o $@ $<

$(SLOT_OBJ): $(SLOT_TEST) asm/slotmap.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -o $@ $<

$(SLOT_CONCURRENCY_OBJ): $(SLOT_CONCURRENCY_TEST) asm/slotmap.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -o $@ $<

$(INDEX_OBJ): $(INDEX_TEST) asm/block_index.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -o $@ $<

$(REQUEST_OBJ): $(REQUEST_TEST) asm/request_pool.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -o $@ $<

$(MATH_BIN): $(MATH_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(FILE_BIN): $(FILE_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(RECORD_BIN): $(RECORD_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(SLOT_BIN): $(SLOT_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(SLOT_CONCURRENCY_BIN): $(SLOT_CONCURRENCY_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(INDEX_BIN): $(INDEX_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(REQUEST_BIN): $(REQUEST_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(IO_FAULT_OBJ): $(IO_FAULT_TEST) asm/file_io.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -o $@ $<

$(IO_FAULT_BIN): $(IO_FAULT_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(COMMIT_FAULT_OBJ): $(COMMIT_FAULT_TEST) asm/file_io.asm asm/crc32c.asm asm/block_record.asm asm/slotmap.asm asm/block_index.asm asm/record_store.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -o $@ $<

$(COMMIT_FAULT_BIN): $(COMMIT_FAULT_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(MANIFEST_OBJ): $(MANIFEST_TEST) asm/crc32c.asm asm/session_manifest.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -o $@ $<

$(MANIFEST_BIN): $(MANIFEST_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(MANIFEST_IO_OBJ): $(MANIFEST_IO_TEST) asm/file_backend.asm asm/file_io.asm asm/crc32c.asm asm/session_manifest.asm asm/session_manifest_io.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -o $@ $<

$(MANIFEST_IO_BIN): $(MANIFEST_IO_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(RECOVERY_OBJ): $(RECOVERY_TEST) asm/file_backend.asm asm/file_io.asm asm/crc32c.asm asm/session_manifest.asm asm/block_record.asm asm/slotmap.asm asm/block_index.asm asm/record_store.asm asm/session_manifest_io.asm asm/restart_recovery.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -o $@ $<

$(RECOVERY_BIN): $(RECOVERY_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(ALLOC_OBJ): $(ALLOC_TEST) asm/file_backend.asm asm/file_io.asm asm/crc32c.asm asm/allocation_ledger.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -o $@ $<

$(ALLOC_BIN): $(ALLOC_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(ALLOC_TXN_OBJ): $(ALLOC_TXN_TEST) | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -w-reloc-rel-dword -o $@ $<

$(BUILD)/txn_file_backend.o: asm/file_backend.asm | $(BUILD)
	$(NASM) -D FLASHKV_MODULAR_BUILD=1 -f elf64 -Wall -Werror -w-reloc-rel-dword -w-reloc-abs-dword -o $@ $<

$(BUILD)/txn_file_io.o: asm/file_io.asm | $(BUILD)
	$(NASM) -D FLASHKV_MODULAR_BUILD=1 -D FLASHKV_TEST_SYSCALL_HOOKS=1 -f elf64 -Wall -Werror -w-reloc-rel-dword -w-reloc-abs-dword -o $@ $<

$(BUILD)/txn_crc32c.o: asm/crc32c.asm | $(BUILD)
	$(NASM) -D FLASHKV_MODULAR_BUILD=1 -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(BUILD)/txn_block_record.o: asm/block_record.asm | $(BUILD)
	$(NASM) -D FLASHKV_MODULAR_BUILD=1 -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(BUILD)/txn_record_store.o: asm/record_store.asm | $(BUILD)
	$(NASM) -D FLASHKV_MODULAR_BUILD=1 -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(BUILD)/txn_slotmap.o: asm/slotmap.asm | $(BUILD)
	$(NASM) -D FLASHKV_MODULAR_BUILD=1 -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(BUILD)/txn_block_index.o: asm/block_index.asm | $(BUILD)
	$(NASM) -D FLASHKV_MODULAR_BUILD=1 -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(BUILD)/txn_session_manifest.o: asm/session_manifest.asm | $(BUILD)
	$(NASM) -D FLASHKV_MODULAR_BUILD=1 -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(BUILD)/txn_session_manifest_io.o: asm/session_manifest_io.asm | $(BUILD)
	$(NASM) -D FLASHKV_MODULAR_BUILD=1 -f elf64 -Wall -Werror -w-reloc-rel-dword -w-reloc-abs-dword -o $@ $<

$(BUILD)/txn_allocation_ledger.o: asm/allocation_ledger.asm | $(BUILD)
	$(NASM) -D FLASHKV_MODULAR_BUILD=1 -D FLASHKV_TEST_ALLOCATION_LEDGER_HOOKS=1 -f elf64 -Wall -Werror -w-reloc-rel-dword -w-reloc-abs-dword -o $@ $<

$(BUILD)/txn_restart_recovery.o: asm/restart_recovery.asm | $(BUILD)
	$(NASM) -D FLASHKV_MODULAR_BUILD=1 -f elf64 -Wall -Werror -w-reloc-rel-dword -w-reloc-abs-dword -o $@ $<

$(ALLOC_TXN_BIN): $(ALLOC_TXN_OBJ) $(ALLOC_TXN_MOD_OBJS)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(QWEN_ADAPTER_OBJ): $(QWEN_ADAPTER_TEST) asm/qwen3_fastq8_adapter.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(QWEN_ADAPTER_BIN): $(QWEN_ADAPTER_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(QWEN_STREAM_OBJ): $(QWEN_STREAM_TEST) asm/qwen3_record_stream.asm asm/block_record.asm asm/crc32c.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(QWEN_STREAM_BIN): $(QWEN_STREAM_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(QWEN_ROUNDTRIP_OBJ): $(QWEN_ROUNDTRIP_TEST) asm/file_backend.asm asm/file_io.asm asm/crc32c.asm asm/block_record.asm asm/slotmap.asm asm/block_index.asm asm/record_store.asm asm/session_manifest.asm asm/session_manifest_io.asm asm/allocation_ledger.asm asm/qwen3_record_stream.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -w-reloc-rel-dword -o $@ $<

$(QWEN_ROUNDTRIP_BIN): $(QWEN_ROUNDTRIP_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^


$(QWEN_METADATA_OBJ): $(QWEN_METADATA_TEST) asm/qwen3_session_metadata.asm asm/crc32c.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(QWEN_METADATA_BIN): $(QWEN_METADATA_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(QWEN_METADATA_IO_OBJ): $(QWEN_METADATA_IO_TEST) asm/file_backend.asm asm/file_io.asm asm/crc32c.asm asm/qwen3_session_metadata.asm asm/qwen3_metadata_sidecar_io.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(QWEN_METADATA_IO_BIN): $(QWEN_METADATA_IO_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^


$(QWEN_SESSION_COMMIT_OBJ): $(QWEN_SESSION_COMMIT_TEST) asm/file_backend.asm asm/file_io.asm asm/crc32c.asm asm/session_manifest.asm asm/session_manifest_io.asm asm/qwen3_session_metadata.asm asm/qwen3_metadata_sidecar_io.asm asm/qwen3_session_commit.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -w-reloc-rel-dword -o $@ $<

$(QWEN_SESSION_COMMIT_BIN): $(QWEN_SESSION_COMMIT_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(QWEN_RECOVERY_META_OBJ): $(QWEN_RECOVERY_META_TEST) asm/qwen3_recovery_metadata.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(QWEN_RECOVERY_META_BIN): $(QWEN_RECOVERY_META_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(QWEN_RECOVERY_MANAGER_OBJ): $(QWEN_RECOVERY_MANAGER_TEST) asm/qwen3_recovery_candidate_gate.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(QWEN_RECOVERY_MANAGER_BIN): $(QWEN_RECOVERY_MANAGER_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(QWEN_RECOVERY_SCAN_OBJ): $(QWEN_RECOVERY_SCAN_TEST) asm/qwen3_recovery_scan_manager.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(QWEN_RECOVERY_SCAN_BIN): $(QWEN_RECOVERY_SCAN_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(QWEN_TENSOR_COVERAGE_OBJ): $(QWEN_TENSOR_COVERAGE_TEST) asm/qwen3_recovery_tensor_coverage.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(QWEN_TENSOR_COVERAGE_BIN): $(QWEN_TENSOR_COVERAGE_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(QWEN_STAGED_RESTORE_OBJ): $(QWEN_STAGED_RESTORE_TEST) asm/qwen3_staged_restore.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(QWEN_STAGED_RESTORE_BIN): $(QWEN_STAGED_RESTORE_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(QWEN_TENSOR_UNPACK_OBJ): $(QWEN_TENSOR_UNPACK_TEST) asm/qwen3_staged_tensor_unpack.asm asm/qwen3_fastq8_adapter.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(QWEN_TENSOR_UNPACK_BIN): $(QWEN_TENSOR_UNPACK_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(QWEN_CAPTURE_OBJ): $(QWEN_CAPTURE_TEST) asm/qwen3_capture_stream.asm asm/block_record.asm asm/crc32c.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-rel-dword -o $@ $<

$(QWEN_CAPTURE_BIN): $(QWEN_CAPTURE_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

check: all
	@$(MATH_BIN); rc=$$?; test $$rc -eq 0
	@echo "PASS: checked arithmetic and CRC-32C primitives"
	@$(FILE_BIN); rc=$$?; test $$rc -eq 0
	@echo "PASS: managed-file safety, positional I/O, sync, truncate, and EOF handling"
	@$(RECORD_BIN); rc=$$?; test $$rc -eq 0
	@echo "PASS: FlashKV v1 record build, validation, and corruption rejection"
	@$(SLOT_BIN); rc=$$?; test $$rc -eq 0
	@echo "PASS: bounded atomic slotmap allocation and release"
	@$(SLOT_CONCURRENCY_BIN); rc=$$?; test $$rc -eq 0
	@echo "PASS: concurrent slot allocation across forked workers"
	@$(INDEX_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: index test exit=$$rc"; exit $$rc; fi
	@echo "PASS: bounded logical-block index insert and lookup"
	@$(REQUEST_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: request-pool test exit=$$rc"; exit $$rc; fi
	@echo "PASS: generation-safe bounded request descriptor lifecycle"
	@$(IO_FAULT_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: I/O fault injection test exit=$$rc"; exit $$rc; fi
	@echo "PASS: injected EINTR, short I/O, ENOSPC, and fdatasync error handling"
	@$(COMMIT_FAULT_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: commit fault test exit=$$rc"; exit $$rc; fi
	@echo "PASS: commit failure at each durability barrier; no torn record accepted"
	@$(MANIFEST_BIN) || { echo "FAIL: session manifest test"; exit 1; }
	@echo "PASS: session manifest canonical encoding, identity, checksums and inventory bounds"
	@$(MANIFEST_IO_BIN) || { echo "FAIL: session manifest publication test"; exit 1; }
	@echo "PASS: durable manifest publication, no-replace semantics and readback"
	@$(RECOVERY_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: restart recovery parser test (stage=$$rc)"; exit $$rc; fi
	@echo "PASS: bounded restart directory scan, candidate loading, record verification and dirent parsing"
	@$(ALLOC_BIN) || { echo "FAIL: allocation ledger test"; exit 1; }
	@echo "PASS: global writer lock, append-only slot reservation, durable generations and torn-tail repair"
	@$(ALLOC_TXN_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: allocation transaction test exit=$$rc"; exit $$rc; fi
	@echo "PASS: cross-session append-only allocation, durable records/manifests, aborted park isolation and read-only recovery"
	@$(QWEN_ADAPTER_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: Qwen3 FAST_Q8 adapter test exit=$$rc"; exit $$rc; fi
	@echo "PASS: Qwen3 FAST_Q8 canonical KV tensor pack/unpack and bounds"
	@if $(QWEN_STREAM_BIN); then :; else echo "FAIL: Qwen3 record framing test"; exit 1; fi
	@echo "PASS: Qwen3 canonical stream framing into FlashKV v1 records"
	@if $(QWEN_ROUNDTRIP_BIN); then :; else echo "FAIL: Qwen3 file-backed stream roundtrip test"; exit 1; fi
	@echo "PASS: Qwen3 file-backed record commit/readback, byte-exact reconstruction, and manifest publication"
	@$(QWEN_METADATA_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: Qwen3 session metadata codec exit=$$rc"; exit $$rc; fi
	@echo "PASS: Qwen3 session metadata envelope encode/decode, CRC, identity and failure atomicity"
	@$(QWEN_METADATA_IO_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: Qwen3 metadata sidecar I/O exit=$$rc"; exit $$rc; fi
	@echo "PASS: Qwen3 metadata sidecar atomic publish, exact reload, corruption and no-replace"
	@$(QWEN_SESSION_COMMIT_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: Qwen3 session commit ordering exit=$$rc"; exit $$rc; fi
	@echo "PASS: Qwen3 metadata identity cross-binding and manifest-last commit ordering"
	@$(QWEN_RECOVERY_META_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: Qwen3 recovery metadata identity gate exit=$$rc"; exit $$rc; fi
	@echo "PASS: Qwen3 recovery sidecar identity gate rejects stale session, generation and fingerprint"
	@$(QWEN_RECOVERY_MANAGER_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: Qwen3 recovery candidate gate exit=$$rc"; exit $$rc; fi
	@echo "PASS: Qwen3 recovery candidate canonical sidecar naming and identity binding"
	@$(QWEN_RECOVERY_SCAN_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: Qwen3 recovery scan manager exit=$$rc"; exit $$rc; fi
	@echo "PASS: Qwen3 recovery scan revalidates manifests/records and fails closed on metadata errors"
	@$(QWEN_TENSOR_COVERAGE_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: Qwen3 tensor coverage test exit=$$rc"; exit $$rc; fi
	@echo "PASS: Qwen3 geometry-derived byte count, contiguous logical IDs, and exact chunk/tail coverage"
	@$(QWEN_STAGED_RESTORE_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: Qwen3 staged restore test exit=$$rc"; exit $$rc; fi
	@echo "PASS: Qwen3 private staging reconstruction, record identity, and failure-safe publication count"
	@$(QWEN_TENSOR_UNPACK_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: Qwen3 staged tensor unpack test exit=$$rc"; exit $$rc; fi
	@echo "PASS: Qwen3 private K/V tensor unpack, geometry bounds, and zeroed unused context tails"
	@$(QWEN_CAPTURE_BIN); rc=$$?; if test $$rc -ne 0; then echo "FAIL: Qwen3 bounded live-KV capture test exit=$$rc"; exit $$rc; fi
	@echo "PASS: Qwen3 direct physical-K/V to bounded FlashKV record capture"

inspect: all
	@file $(MATH_BIN) $(FILE_BIN) $(RECORD_BIN) $(SLOT_BIN) $(SLOT_CONCURRENCY_BIN) $(INDEX_BIN) $(REQUEST_BIN) $(IO_FAULT_BIN) $(COMMIT_FAULT_BIN) $(MANIFEST_BIN) $(MANIFEST_IO_BIN) $(RECOVERY_BIN) $(ALLOC_BIN) $(ALLOC_TXN_BIN) $(QWEN_ADAPTER_BIN) $(QWEN_STREAM_BIN) $(QWEN_ROUNDTRIP_BIN) $(QWEN_METADATA_BIN) $(QWEN_METADATA_IO_BIN) $(QWEN_SESSION_COMMIT_BIN) $(QWEN_RECOVERY_META_BIN) $(QWEN_RECOVERY_MANAGER_BIN) $(QWEN_RECOVERY_SCAN_BIN) $(QWEN_TENSOR_COVERAGE_BIN)
	@readelf -h $(MATH_BIN)
	@readelf -h $(FILE_BIN)
	@readelf -h $(RECORD_BIN)
	@readelf -h $(SLOT_BIN)
	@readelf -h $(SLOT_CONCURRENCY_BIN)
	@readelf -h $(INDEX_BIN)
	@readelf -h $(REQUEST_BIN)
	@readelf -h $(IO_FAULT_BIN)
	@readelf -h $(COMMIT_FAULT_BIN)
	@readelf -h $(MANIFEST_BIN)
	@readelf -h $(MANIFEST_IO_BIN)
	@readelf -h $(RECOVERY_BIN)
	@readelf -h $(ALLOC_BIN)
	@readelf -h $(ALLOC_TXN_BIN)
	@readelf -h $(QWEN_ADAPTER_BIN)
	@readelf -h $(QWEN_STREAM_BIN)
	@readelf -h $(QWEN_ROUNDTRIP_BIN)
	@readelf -h $(QWEN_METADATA_BIN)
	@readelf -h $(QWEN_METADATA_IO_BIN)
	@readelf -h $(QWEN_SESSION_COMMIT_BIN)
	@readelf -h $(QWEN_RECOVERY_META_BIN)
	@readelf -h $(QWEN_RECOVERY_MANAGER_BIN)
	@readelf -h $(QWEN_RECOVERY_SCAN_BIN)
	@readelf -h $(QWEN_TENSOR_COVERAGE_BIN)
	@readelf -h $(QWEN_STAGED_RESTORE_BIN)
	@readelf -h $(QWEN_TENSOR_UNPACK_BIN)
	@readelf -h $(QWEN_CAPTURE_BIN)
	@readelf -d $(MATH_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: math test has no dynamic section"
	@readelf -d $(FILE_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: file test has no dynamic section"
	@readelf -d $(RECORD_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: record test has no dynamic section"
	@readelf -d $(SLOT_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: slotmap test has no dynamic section"
	@readelf -d $(SLOT_CONCURRENCY_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: slotmap concurrency test has no dynamic section"
	@readelf -d $(INDEX_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: index test has no dynamic section"
	@readelf -d $(REQUEST_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: request pool test has no dynamic section"
	@readelf -d $(IO_FAULT_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: I/O fault test has no dynamic section"
	@readelf -d $(COMMIT_FAULT_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: commit fault test has no dynamic section"
	@readelf -d $(MANIFEST_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: session manifest test has no dynamic section"
	@readelf -d $(MANIFEST_IO_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: session manifest I/O test has no dynamic section"
	@readelf -d $(RECOVERY_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: restart recovery test has no dynamic section"
	@readelf -d $(ALLOC_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: allocation ledger test has no dynamic section"
	@readelf -d $(ALLOC_TXN_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: allocation transaction test has no dynamic section"
	@readelf -d $(QWEN_ADAPTER_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: Qwen3 adapter test has no dynamic section"
	@readelf -d $(QWEN_STREAM_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: Qwen3 record stream test has no dynamic section"
	@readelf -d $(QWEN_ROUNDTRIP_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: Qwen3 stream roundtrip test has no dynamic section"
	@readelf -d $(QWEN_METADATA_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: Qwen3 metadata codec test has no dynamic section"
	@readelf -d $(QWEN_METADATA_IO_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: Qwen3 metadata sidecar test has no dynamic section"
	@readelf -d $(QWEN_SESSION_COMMIT_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: Qwen3 session commit test has no dynamic section"
	@readelf -d $(QWEN_RECOVERY_META_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: Qwen3 recovery metadata gate test has no dynamic section"
	@readelf -d $(QWEN_RECOVERY_MANAGER_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: Qwen3 recovery candidate gate test has no dynamic section"
	@readelf -d $(QWEN_RECOVERY_SCAN_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: Qwen3 recovery scan manager test has no dynamic section"
	@readelf -d $(QWEN_TENSOR_COVERAGE_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: Qwen3 tensor coverage test has no dynamic section"
	@readelf -d $(QWEN_STAGED_RESTORE_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: Qwen3 staged restore test has no dynamic section"
	@readelf -d $(QWEN_TENSOR_UNPACK_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: Qwen3 staged tensor unpack test has no dynamic section"
	@readelf -d $(QWEN_CAPTURE_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: Qwen3 bounded capture test has no dynamic section"

clean:
	rm -rf $(BUILD)
