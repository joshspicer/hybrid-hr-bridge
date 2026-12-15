# make check     lint + ES5 compile check
# make test      run tests/*.hrtest in the emulator
# make run       try it in the emulator (keys: t/m/b press, T/M/B hold, q quit)
# make dev       rebuild + reinstall on every save (needs HR_PHONE / HR_TOKEN from the iPhone app)
# make install   build and install once
HRTOOL ?= hrtool
all: check test build
check:
	$(HRTOOL) check .
test:
	$(HRTOOL) test .
run:
	$(HRTOOL) emulate .
dev:
	$(HRTOOL) dev .
build:
	$(HRTOOL) build .
install: build
	$(HRTOOL) install build/*.wapp
clean:
	rm -rf build/files/code build/*.wapp .hremu
.PHONY: all check test run dev build install clean
# The iPhone app ships this app and installs a copy per button (AppModel+Shortcuts.swift).
bundle: build
	cp build/shortcutApp.wapp ../../hybridHRBridge/hybridHRBridge/WatchApps/shortcutApp.wapp
.PHONY: bundle
