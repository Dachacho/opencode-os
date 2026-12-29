.PHONY: build run shell ephemeral install uninstall reset clean distclean dev-run help

IMAGE_OUT := build/out/rootfs.sqsh
STATE_IMG := build/state.img
BINDIR ?= /usr/local/bin

help: ## Show available targets
	@awk 'BEGIN {FS = ":.*##"} /^[a-zA-Z0-9_-]+:.*##/ {printf "  make %-12s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

$(IMAGE_OUT):
	@python3 scripts/build-image.py

build: ## Build the immutable Alpine + OpenCode squashfs image (build/out/)
	@python3 scripts/build-image.py

run: $(IMAGE_OUT) ## Boot straight into OpenCode (optional WORKDIR=./my-repo PORTS=3000)
	@./scripts/run.sh $(if $(WORKDIR),"$(WORKDIR)")

shell: $(IMAGE_OUT) ## Boot into a shell inside the VM (optional WORKDIR=./my-repo PORTS=3000)
	@./scripts/run.sh --shell $(if $(WORKDIR),"$(WORKDIR)")

ephemeral: $(IMAGE_OUT) ## Boot with a tmpfs /home/agent (optional WORKDIR=./my-repo PORTS=3000)
	@./scripts/run.sh --ephemeral $(if $(WORKDIR),"$(WORKDIR)")

install: ## Symlink opencode-os into BINDIR (default: /usr/local/bin)
	@bindir="$(BINDIR)"; case "$$bindir" in "~") bindir="$$HOME";; "~/"*) bindir="$$HOME/$${bindir#\~/}";; esac; \
	mkdir -p "$$bindir" 2>/dev/null || { echo "Cannot create $$bindir — run 'make install BINDIR=~/.local/bin' or 'sudo make install'" >&2; exit 1; }; \
	[ -w "$$bindir" ] || { echo "$$bindir is not writable — run 'make install BINDIR=~/.local/bin' or 'sudo make install'" >&2; exit 1; }; \
	ln -sf "$(CURDIR)/opencode-os" "$$bindir/opencode-os"; \
	echo "installed $$bindir/opencode-os -> $(CURDIR)/opencode-os"

uninstall: ## Remove the opencode-os symlink from BINDIR
	@bindir="$(BINDIR)"; case "$$bindir" in "~") bindir="$$HOME";; "~/"*) bindir="$$HOME/$${bindir#\~/}";; esac; \
	if [ -L "$$bindir/opencode-os" ]; then \
		target="$$(readlink "$$bindir/opencode-os")"; \
		case "$$target" in \
			"$(CURDIR)/"*) \
				rm -f "$$bindir/opencode-os"; \
				echo "removed $$bindir/opencode-os" ;; \
			*) \
				echo "$$bindir/opencode-os points to $$target (not this repo); leaving it untouched" >&2; \
				exit 1 ;; \
		esac; \
	elif [ -e "$$bindir/opencode-os" ]; then \
		echo "$$bindir/opencode-os exists and is not a symlink; leaving it untouched" >&2; \
		exit 1; \
	else \
		echo "$$bindir/opencode-os is not installed"; \
	fi

reset: ## Wipe persistent state disk (next boot starts factory-clean)
	@rm -f $(STATE_IMG)
	@echo "state reset ($(STATE_IMG) removed)"

clean: ## Remove built image and state disk (keeps downloaded ISO/tarball cache)
	@rm -rf build/out build/.boot-cache $(STATE_IMG)

distclean: ## Remove entire build/ directory including cached downloads
	@rm -rf build

dev-run: ## Legacy live-ISO boot (installs OpenCode in RAM each boot)
	@./scripts/dev-run.sh
