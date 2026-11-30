SWIFT ?= swiftc
BIN := bin/wechat

.PHONY: all build check clean

all: build

build:
	$(SWIFT) -O main.swift alerts.swift send.swift group.swift files.swift dispatch.swift -o $(BIN)

check: build
	$(BIN) doctor

clean:
	rm -f $(BIN)
