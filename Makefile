NASM ?= nasm
LD ?= ld
BUILD := build
TEST := tests/test_checked_math.asm
TEST_OBJ := $(BUILD)/test_checked_math.o
BIN := $(BUILD)/test-checked-math

.PHONY: all check clean inspect

all: $(BIN)

$(BUILD):
	mkdir -p $@

$(TEST_OBJ): $(TEST) asm/checked_math.asm asm/crc32c.asm | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -o $@ $<

$(BIN): $(TEST_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

check: $(BIN)
	@$(BIN); rc=$$?; test $$rc -eq 0
	@echo "PASS: checked arithmetic and CRC-32C primitives"

inspect: $(BIN)
	@file $(BIN)
	@readelf -h $(BIN)
	@readelf -d $(BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: no dynamic section"

clean:
	rm -rf $(BUILD)
