NASM ?= nasm
LD ?= ld
BUILD := build
ASM := asm/checked_math.asm
TEST := tests/test_checked_math.asm
OBJ := $(BUILD)/checked_math.o
TEST_OBJ := $(BUILD)/test_checked_math.o
BIN := $(BUILD)/test-checked-math

.PHONY: all check clean inspect

all: $(BIN)

$(BUILD):
	mkdir -p $@

$(OBJ): $(ASM) | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -o $@ $<

$(TEST_OBJ): $(TEST) | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -o $@ $<

$(BIN): $(OBJ) $(TEST_OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $^

check: $(BIN)
	@$(BIN); rc=$$?; test $$rc -eq 0
	@echo "PASS: checked add/multiply/alignment primitives"

inspect: $(BIN)
	@file $(BIN)
	@readelf -h $(BIN)
	@readelf -d $(BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: no dynamic section"

clean:
	rm -rf $(BUILD)
