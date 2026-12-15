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
# The iPhone app ships this face (WatchFace.swift).
# Frame images, layouts and every design (art/layouts.py VARIANTS) as its own face: build/<identifier>.wapp.
art:
	HRTOOL=$(HRTOOL) sh art/build.sh
bundle: art
	cp build/ataGlance.wapp build/ataGlanceSplit.wapp ../../hybridHRBridge/hybridHRBridge/WatchApps/
# A face for measuring where text sits in a pill on the real watch (art/layouts.py TEXT_DY).
calibrate:
	HRTOOL=$(HRTOOL) sh art/calibrate.sh
.PHONY: bundle art calibrate
