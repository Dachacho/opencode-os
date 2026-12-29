.PHONY: build run shell ephemeral reset clean distclean dev-run help

IMAGE_OUT := build/out/rootfs.sqsh
STATE_IMG := build/state.img

help: ## Show available targets
	@awk 'BEGIN {FS = ":.*##"} /^[a-zA-Z0-9_-]+:.*##/ {printf "  make %-12s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

$(IMAGE_OUT):
	@python3 scripts/build-image.py

build: ## Build the immutable Alpine + OpenCode squashfs image (build/out/)
	@python3 scripts/build-image.py

run: $(IMAGE_OUT) ## Boot straight into OpenCode (optional WORKDIR=./my-repo)
	@./scripts/run.sh $(if $(WORKDIR),"$(WORKDIR)")

shell: $(IMAGE_OUT) ## Boot into a shell inside the VM (optional WORKDIR=./my-repo)
	@./scripts/run.sh --shell $(if $(WORKDIR),"$(WORKDIR)")

ephemeral: $(IMAGE_OUT) ## Boot with a tmpfs /home/agent (optional WORKDIR=./my-repo)
	@./scripts/run.sh --ephemeral $(if $(WORKDIR),"$(WORKDIR)")

reset: ## Wipe persistent state disk (next boot starts factory-clean)
	@rm -f $(STATE_IMG)
	@echo "state reset ($(STATE_IMG) removed)"

clean: ## Remove built image and state disk (keeps downloaded ISO/tarball cache)
	@rm -rf build/out build/.boot-cache $(STATE_IMG)

distclean: ## Remove entire build/ directory including cached downloads
	@rm -rf build

dev-run: ## Legacy live-ISO boot (installs OpenCode in RAM each boot)
	@./scripts/dev-run.sh
