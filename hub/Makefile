SOURCES := $(wildcard src/*.erl)
OUT := build/pulse

all: $(OUT)/ebin/pulse.app
	mkdir -p $(OUT)/priv/web
	if [ -d ../web/dist ]; then cp ../web/dist/* $(OUT)/priv/web/; fi

$(OUT)/ebin/pulse.app: $(SOURCES) src/pulse.app.src
	mkdir -p $(OUT)/ebin
	erlc -Wall -Werror -o $(OUT)/ebin $(SOURCES)
	cp src/pulse.app.src $@

test: all
	mkdir -p build/test
	erlc -Wall -Werror -o build/test test/pulse_tests.erl
	erl -noinput -pa $(OUT)/ebin build/test -eval 'case eunit:test(pulse_tests) of ok -> halt(0); _ -> halt(1) end.'

clean:
	rm -rf build

.PHONY: all test clean
