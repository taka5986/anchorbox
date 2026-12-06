PREFIX ?= /usr/local
SH_SCRIPTS := share/anchorbox/guest/pin-resolv.sh tests/fixtures/limactl

.PHONY: check test shellcheck install

check: shellcheck test

# Source directives are relative to the working directory (shellcheck 0.9).
shellcheck:
	cd bin && shellcheck -s bash -x anchorbox
	cd tests && shellcheck -s bash -x helpers.sh run.sh test_*.sh
	cd share/anchorbox/guest && shellcheck -s bash provision.sh firewall.sh render-nft.sh check.sh
	shellcheck -s sh $(SH_SCRIPTS)
	shellcheck -s bash share/anchorbox/completions/anchorbox.bash

test:
	bash tests/run.sh

install:
	install -d "$(DESTDIR)$(PREFIX)/bin" \
		"$(DESTDIR)$(PREFIX)/lib/anchorbox" \
		"$(DESTDIR)$(PREFIX)/share/anchorbox"
	install -m 0755 bin/anchorbox "$(DESTDIR)$(PREFIX)/bin/anchorbox"
	install -m 0644 lib/anchorbox/*.sh "$(DESTDIR)$(PREFIX)/lib/anchorbox/"
	cp -a share/anchorbox/. "$(DESTDIR)$(PREFIX)/share/anchorbox/"
	find "$(DESTDIR)$(PREFIX)/share/anchorbox" -type d -exec chmod 0755 {} \;
	find "$(DESTDIR)$(PREFIX)/share/anchorbox" -type f -exec chmod 0644 {} \;
	chmod 0755 "$(DESTDIR)$(PREFIX)/share/anchorbox/guest/"*.sh \
		"$(DESTDIR)$(PREFIX)/share/anchorbox/guest/"*.py
