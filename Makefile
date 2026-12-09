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
RESTART_ENUM_TEST := tests/test_restart_enumeration.asm
GETDENTS_TEST := tests/test_getdents64_syscall.asm
MANIFEST_VERIFY_TEST := tests/test_manifest_record_verify.asm
RECOVERY_CATALOG_TEST := tests/test_recovery_catalog.asm
ADAPTER_COVERAGE_TEST := tests/test_adapter_coverage.asm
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
RESTART_ENUM_OBJ := $(BUILD)/test_restart_enumeration.o
GETDENTS_OBJ := $(BUILD)/test_getdents64_syscall.o
MANIFEST_VERIFY_OBJ := $(BUILD)/test_manifest_record_verify.o
RECOVERY_CATALOG_OBJ := $(BUILD)/test_recovery_catalog.o
ADAPTER_COVERAGE_OBJ := $(BUILD)/test_adapter_coverage.o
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
RESTART_ENUM_BIN := $(BUILD)/test-restart-enumeration
GETDENTS_BIN := $(BUILD)/test-getdents64-syscall
MANIFEST_VERIFY_BIN := $(BUILD)/test-manifest-record-verify
RECOVERY_CATALOG_BIN := $(BUILD)/test-recovery-catalog
ADAPTER_COVERAGE_BIN := $(BUILD)/test-adapter-coverage

.PHONY: all check clean inspect

all: $(MATH_BIN) $(FILE_BIN) $(RECORD_BIN) $(SLOT_BIN) $(SLOT_CONCURRENCY_BIN) $(INDEX_BIN) $(REQUEST_BIN) $(IO_FAULT_BIN) $(COMMIT_FAULT_BIN) $(MANIFEST_BIN) $(MANIFEST_IO_BIN) $(RESTART_ENUM_BIN) $(GETDENTS_BIN) $(MANIFEST_VERIFY_BIN) $(RECOVERY_CATALOG_BIN) $(ADAPTER_COVERAGE_BIN)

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

$(MANIFEST_IO_OBJ): $(MANIFEST_IO_TEST) asm/file_backend.asm asm/file_io.asm asm/crc32c.asm asm/session_manifest.asm asm/restart_enumeration.asm asm/session_manifest_io.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -o $@ $<

$(MANIFEST_IO_BIN): $(MANIFEST_IO_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(RESTART_ENUM_OBJ): $(RESTART_ENUM_TEST) asm/restart_enumeration.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -o $@ $<

$(RESTART_ENUM_BIN): $(RESTART_ENUM_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(GETDENTS_OBJ): $(GETDENTS_TEST) asm/restart_enumeration.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -o $@ $<

$(GETDENTS_BIN): $(GETDENTS_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(MANIFEST_VERIFY_OBJ): $(MANIFEST_VERIFY_TEST) asm/file_backend.asm asm/file_io.asm asm/crc32c.asm asm/block_record.asm asm/session_manifest.asm asm/restart_enumeration.asm asm/session_manifest_io.asm asm/manifest_record_verify.asm asm/recovery_candidate.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -w-reloc-abs-qword -w-reloc-rel-dword -o $@ $<

$(MANIFEST_VERIFY_BIN): $(MANIFEST_VERIFY_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(RECOVERY_CATALOG_OBJ): $(RECOVERY_CATALOG_TEST) asm/restart_enumeration.asm asm/recovery_catalog.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -w-reloc-rel-dword -o $@ $<

$(RECOVERY_CATALOG_BIN): $(RECOVERY_CATALOG_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(ADAPTER_COVERAGE_OBJ): $(ADAPTER_COVERAGE_TEST) asm/crc32c.asm asm/session_manifest.asm asm/adapter_coverage.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -w-reloc-abs-dword -w-reloc-abs-qword -w-reloc-rel-dword -o $@ $<

$(ADAPTER_COVERAGE_BIN): $(ADAPTER_COVERAGE_OBJ)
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
	@$(MANIFEST_VERIFY_BIN) || { echo "FAIL: manifest record-set verification test"; exit 1; }
	@echo "PASS: complete manifest-to-record verification, unique slots and record identity"
	@$(RESTART_ENUM_BIN) || { echo "FAIL: restart enumeration parser test"; exit 1; }
	@echo "PASS: bounded getdents64 record parsing and canonical manifest filename decoding"
	@$(GETDENTS_BIN) || { echo "FAIL: getdents64 syscall test"; exit 1; }
	@echo "PASS: live bounded getdents64 syscall and directory record iteration"
	@$(RECOVERY_CATALOG_BIN) || { echo "FAIL: recovery catalog test"; exit 1; }
	@echo "PASS: bounded generation catalog, duplicate rejection and session conflict reporting"
	@$(ADAPTER_COVERAGE_BIN) || { rc=$?; echo "FAIL: adapter coverage test exit=$rc"; exit $rc; }
	@echo "PASS: exact adapter identity, tensor coverage, gap/overlap and duplicate rejection"

inspect: all
	@file $(MATH_BIN) $(FILE_BIN) $(RECORD_BIN) $(SLOT_BIN) $(SLOT_CONCURRENCY_BIN) $(INDEX_BIN) $(REQUEST_BIN) $(IO_FAULT_BIN) $(COMMIT_FAULT_BIN) $(MANIFEST_BIN) $(MANIFEST_IO_BIN) $(RESTART_ENUM_BIN) $(GETDENTS_BIN) $(MANIFEST_VERIFY_BIN) $(RECOVERY_CATALOG_BIN) $(ADAPTER_COVERAGE_BIN)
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
	@readelf -h $(RESTART_ENUM_BIN)
	@readelf -h $(GETDENTS_BIN)
	@readelf -h $(MANIFEST_VERIFY_BIN)
	@readelf -h $(RECOVERY_CATALOG_BIN)
	@readelf -h $(ADAPTER_COVERAGE_BIN)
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
	@readelf -d $(RESTART_ENUM_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: restart enumeration test has no dynamic section"
	@readelf -d $(GETDENTS_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: getdents64 syscall test has no dynamic section"
	@readelf -d $(MANIFEST_VERIFY_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: manifest record verifier test has no dynamic section"
	@readelf -d $(RECOVERY_CATALOG_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: recovery catalog test has no dynamic section"
	@readelf -d $(ADAPTER_COVERAGE_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: adapter coverage test has no dynamic section"

clean:
	rm -rf $(BUILD)
