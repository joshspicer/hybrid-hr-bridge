# Every app in this folder: `make` checks, tests and builds all of them.
#   make test        emulator tests only (no jerry-snapshot needed)
#   make new NAME=pomodoro FROM=glance   start a new app from an existing one
HRTOOL ?= hrtool
APPS := $(patsubst %/app.js,%,$(wildcard */app.js))

all: check test build
check:
	@for a in $(APPS); do $(HRTOOL) check $$a || exit 1; done
test:
	@for a in $(APPS); do echo "── $$a"; $(HRTOOL) test $$a || exit 1; done
build:
	@for a in $(APPS); do $(HRTOOL) build $$a || exit 1; done
new:
	$(HRTOOL) init $(NAME) --id $(NAME)App $(if $(FROM),--from $(FROM))
clean:
	@for a in $(APPS); do rm -rf $$a/.hremu $$a/build/files/code $$a/build/*.wapp; done
.PHONY: all check test build new clean
