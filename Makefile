NASM ?= nasm
LD ?= ld
BUILD := build
ASM := asm/flashkv_smoke.asm
OBJ := $(BUILD)/flashkv_smoke.o
BIN := $(BUILD)/flashkv-smoke

.PHONY: all check clean inspect

all: $(BIN)

$(BUILD):
	mkdir -p $@

$(OBJ): $(ASM) | $(BUILD)
	$(NASM) -f elf64 -Wall -Werror -o $@ $<

$(BIN): $(OBJ)
	$(LD) -static -nostdlib -z noexecstack -o $@ $<

check: $(BIN)
	@$(BIN); rc=$$?; test $$rc -eq 0
	@echo "PASS: NASM-only syscall smoke test"

inspect: $(BIN)
	@file $(BIN)
	@readelf -h $(BIN)
	@readelf -d $(BIN) 2>&1 | grep -q "There is no dynamic section" && echo "PASS: no dynamic section"

clean:
	rm -rf $(BUILD)
