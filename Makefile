# The built module is moved into place, never written over: a running Emacs has
# the old file mapped into memory, and writing over that would crash it.
#
# The module is in the repository, so that installing the package needs no
# Xcode.  Commit it together with the Swift change it was built from.
module = emacs-widgets-module.dylib

.PHONY: build clean
build:
	swift build -c release -Xlinker -S
	cp .build/release/libEmacsWidgets.dylib $(module).new
	mv -f $(module).new $(module)

clean:
	rm -rf .build
