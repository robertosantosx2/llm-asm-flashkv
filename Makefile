NASM ?= nasm
LD ?= ld
BUILD := build
MATH_TEST := tests/test_checked_math.asm
FILE_TEST := tests/test_file_backend.asm
MATH_OBJ := $(BUILD)/test_checked_math.o
FILE_OBJ := $(BUILD)/test_file_backend.o
MATH_BIN := $(BUILD)/test-checked-math
FILE_BIN := $(BUILD)/test-file-backend

.PHONY: all check clean inspect

all: $(MATH_BIN) $(FILE_BIN)

$(BUILD):
	mkdir -p $@

$(MATH_OBJ): $(MATH_TEST) asm/checked_math.asm asm/crc32c.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -o $@ $<

$(FILE_OBJ): $(FILE_TEST) asm/file_backend.asm asm/file_io.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -o $@ $<

$(MATH_BIN): $(MATH_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

$(FILE_BIN): $(FILE_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

check: all
	@$(MATH_BIN); rc=$$?; test $$rc -eq 0
	@echo "PASS: checked arithmetic and CRC-32C primitives"
	@$(FILE_BIN); rc=$$?; test $$rc -eq 0
	@echo "PASS: managed-file safety, positional I/O, sync, truncate, and EOF handling"

inspect: all
	@file $(MATH_BIN) $(FILE_BIN)
	@readelf -h $(MATH_BIN)
	@readelf -h $(FILE_BIN)
	@readelf -d $(MATH_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: math test has no dynamic section"
	@readelf -d $(FILE_BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: file test has no dynamic section"

clean:
	rm -rf $(BUILD)
