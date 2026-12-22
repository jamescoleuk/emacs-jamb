# The built module is moved into place, never written over: a running Emacs has
# the old file mapped into memory, and writing over that would crash it.
module = emacs-widgets-module.dylib

.PHONY: build stamp clean
build:
	swift build -c release -Xlinker -S
	cp .build/release/libEmacsWidgets.dylib $(module).new
	mv -f $(module).new $(module)

# Put the checksum of a new build into the Lisp code, for a release.
stamp: build
	sed -i '' "s/\"[0-9a-f]\{64\}\"/\"$$(shasum -a 256 $(module) | cut -d ' ' -f 1)\"/" emacs-widgets.el

clean:
	rm -rf .build
