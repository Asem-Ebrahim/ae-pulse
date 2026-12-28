knock: knock.asm
	nasm -f elf64 -w+all -w-reloc -w+error -o knock.o $<
	ld -static -s -z noexecstack -o $@ knock.o

test: knock
	sh test.sh

clean:
	rm -f knock knock.o

.PHONY: test clean
