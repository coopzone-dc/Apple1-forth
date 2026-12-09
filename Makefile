# Makefile for the Apple-1 Forth (forth6502)
#
#   make        build forth6502.bin and forth6502.hex (WozMon format)
#   make bin    just the binary
#   make woz    just the WozMon hex text
#   make clean  remove generated files
#
# Needs: ca65 and ld65 (cc65 package), plus od and awk (any Linux/macOS).
# The load address must match "start" in forth6502.cfg ($0300).

NAME    = forth6502
# Load address in hex, as typed into WozMon
ORG     = 300

CA65    = ca65
LD65    = ld65

.PHONY: all bin woz clean size
all: bin woz size

bin: $(NAME).bin
woz: $(NAME).hex

$(NAME).o: $(NAME).s
	$(CA65) -o $@ $<

$(NAME).bin: $(NAME).o $(NAME).cfg
	$(LD65) -C $(NAME).cfg -o $@ $(NAME).o

# WozMon format: "ADDR: xx xx xx xx xx xx xx xx", 8 bytes per line, upper case.
# Paste the result into WozMon, then run it with  <ORG>R
$(NAME).hex: $(NAME).bin
	od -An -v -tx1 -w8 $< | awk -v org=$$((0x$(ORG))) '\
	  { printf "%X:", org + 8*(NR-1); \
	    for (i = 1; i <= NF; i++) printf " %s", toupper($$i); \
	    printf "\n" }' > $@

size: $(NAME).bin
	@echo "$(NAME).bin: `wc -c < $<` bytes, load at \$$$(ORG), end at $$(printf '%X' $$((0x$(ORG) + `wc -c < $<` - 1)))"

clean:
	rm -f $(NAME).o $(NAME).bin $(NAME).hex
