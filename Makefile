# Top level Makefile  # DO NOT remove this line!

# Make! Be silent, unless in debug mode
ifndef DEBUG_ABA
.SILENT:
MAKEFLAGS += --no-print-directory
endif

# Recipes start scripts. Those scripts need the repo root, which is this directory.
ABA_ROOT := $(abspath .)
export ABA_ROOT

TEMPLATES = $(ABA_ROOT)/templates
SCRIPTS   = $(ABA_ROOT)/scripts
include $(TEMPLATES)/cli-arg.mk
name     ?= standard	# def. cluster name
type     ?=		# cluster type (sno|compact|standard), empty = use existing or template default
#light    ?=		# by def. do not create light install bundle
MIRROR_CMDS := save load sync verify status register unregister password pw uninstall

#debug = $(strip $(shell printf "%s" "$$DEBUG_ABA"))

.PHONY: aba
aba:  ## Run aba in interactive mode, to set up 'aba.conf'
	aba --interactive

aba.conf:
	aba

.PHONY: version
version: ## Show ABA version
	@aba --aba-version

##@ Help-related tasks
.PHONY: help
help: ## Help
	@cat others/help-aba.txt

init: aba .init
.init: 
	@make -sC mirror rpms

###vmw: vmware.conf  ## Configure and use vSphere or ESXi to install OpenShift
###vmware.conf:
.PHONY: vmw
vmw:
	@$(SCRIPTS)/run-once.sh -q -w -i cli:download:govc -- make -sC cli download-govc
	@$(SCRIPTS)/run-once.sh -w -m "Installing govc" -i cli:install:govc -- make -sC cli govc
	@$(SCRIPTS)/install-vmware.conf.sh #  $(debug)

.PHONY: kvm
kvm:
	@$(SCRIPTS)/install-kvm.conf.sh

.PHONY: bm
bm:
	#@rm -f vmware.conf kvm.conf  # We should keep those 

#.PHONY: cli
#cli:  ## Download and install the CLI binaries into ~/bin
#	@echo "Run either one of:"
#	@echo "  aba -d cli install"
#	@echo "  cd cli && aba install"

# DEPRECATED: catalog target replaced by download_all_catalogs() and wait_for_all_catalogs() 
# helper functions in scripts/include_all.sh. Use those directly instead.
#
#.PHONY: catalog
## -s needed here 'cos the download runs in the background (called by aba) and we don't want any output
#catalog: ## Render all the latest Operators into a helper file which can be used in an imageset config file. 
##	@make -sC cli oc-mirror >/dev/null 2>&1
#	@make -C mirror catalog bg=$(bg)

# These are the targets needed to create the 'bundle' archive
#.PHONY: bundle
# Note: '@' used to ensure tar format is not corrupted when using out=-
#bundle:  ## Create an install bundle to be tranferred into the air-gapped env. Example: aba bundle --out /path/to/archive/bundle or -
#	@$(SCRIPTS)/make-bundle.sh -o $(out) $(light) $(force)

.PHONY: tar
tar:  ## Archive the full repo, e.g. aba tar --out /dev/path/to/thumbdrive. Default output is /tmp/aba-backup-$(USER).tar. Use --out - to send tar output to stdout. Used by aba bundle.
	@$(SCRIPTS)/cli-download-all.sh --wait >&2
	$(SCRIPTS)/backup.sh $(if $(clusters),--primed) $(out)

# Note, the '@' is required for valid tar format output!
.PHONY: tarrepo
tarrepo:  ## Archive the repo *excluding* the aba/mirror/mirror_*.tar files. Works in the same way as 'aba tar'.
	@$(SCRIPTS)/cli-download-all.sh --wait >&2
	@$(SCRIPTS)/backup.sh --repo $(if $(clusters),--primed) $(out)

.PHONY: download
download:  ## Download all required CLI install files (use: aba -d cli download). 
	@echo [ABA] "Run either one of:"
	@echo [ABA] "  aba -d cli $@"
	@echo [ABA] "  cd cli && aba $@"

#.PHONY: save load sync verify
#save load sync verify:
.PHONY: $(MIRROR_CMDS)
$(MIRROR_CMDS):
	@echo [ABA] "Run either one of:"
	@echo [ABA] "  aba -d mirror $@"
	@echo [ABA] "  cd mirror && aba $@"

#.PHONY: load
#load:
#	@echo "Run either one of:"
#	@echo "  aba -d mirror $@"
#	@echo "  cd mirror && aba $@"
#
#.PHONY: sync
#sync:
#	@echo "Run either one of:"
#	@echo "  aba -d mirror $@"
#	@echo "  cd mirror && aba $@"
#
#.PHONY: verify
#verify:
#	@echo "Run either one of:"
#	@echo "  aba -d mirror $@"
#	@echo "  cd mirror && aba $@"

.PHONY: mirror
mirror: aba.conf  ## Create a named mirror directory, e.g. aba mirror --name mymirror
	$(SCRIPTS)/setup-mirror.sh name=$(name)

.PHONY: cluster
cluster:  aba.conf  ## Initialize install dir and install OpenShift with your optional choice of topology (type), e.g. aba cluster --name mycluster [--type sno|compact|standard] [--step <step>] [--starting-ip <ip>] [--api-vip <ip>] [--ingress-vip <ip>] [--image-source <mirror|proxy|direct|name>]
	$(SCRIPTS)/setup-cluster.sh name=$(name) type=$(type) target=$(target) starting_ip=$(call cli_arg,starting_ip) ports=$(call cli_arg,ports) ingress_vip=$(call cli_arg,ingress_vip) image_source=$(call cli_arg,image_source) master_cpu_count=$(call cli_arg,master_cpu_count) master_mem=$(call cli_arg,master_mem) worker_cpu_count=$(call cli_arg,worker_cpu_count) worker_mem=$(call cli_arg,worker_mem) data_disk=$(call cli_arg,data_disk) api_vip=$(call cli_arg,api_vip) num_workers=$(call cli_arg,num_workers) num_masters=$(call cli_arg,num_masters) vlan=$(call cli_arg,vlan) ssh_key_file=$(call cli_arg,ssh_key_file)

#FIXME: Remove? Use -a
.PHONY: ask
ask: # Automatically accept the default answer to all prompts. Set 'ask' in aba.conf to 'true'.
	@[ ! -s $(ABA_ROOT)/aba.conf ] && cp $(ABA_ROOT)/templates/aba.conf $(ABA_ROOT)/aba.conf || true
	@[ -s $(ABA_ROOT)/aba.conf ] && sed -i "s/^ask=.*/ask=true/g" $(ABA_ROOT)/aba.conf && echo [ABA] value ask has been set to true in aba.conf.
#.PHONY: setask
#setask: ask

.PHONY: noask
noask:  # Disable prompts. Use 'aba --noask' or 'aba -Y' instead.
	@[ ! -s $(ABA_ROOT)/aba.conf ] && cp $(ABA_ROOT)/templates/aba.conf $(ABA_ROOT)/aba.conf || true
	@[ -s $(ABA_ROOT)/aba.conf ] && sed -i "s/^ask=.*/ask=false/g" $(ABA_ROOT)/aba.conf && echo [ABA] value ask has been set to false in aba.conf.
#.PHONY: setnoask
#setnoask: noask

.PHONY: clean
clean: ## Clean up all temporary files.
	test -f mirror/Makefile && make -sC mirror clean || true
	rm -f ~/.aba.previous.backup
	rm -f ~/.aba.conf.created
	rm -f .aba.conf.seen

.PHONY: reset
reset: # Clean up *everything*.  Only use if you know what you are doing! Note that this does not run 'aba uninstall' to uninstall the mirror.
	$(SCRIPTS)/reset-gate.sh $(force)
	$(SCRIPTS)/cleanup-runner.sh
	make -sC cli reset
	test -f mirror/Makefile && make -sC mirror reset || true
	test -f vmware.conf && mv vmware.conf vmware.conf.bk || true
	test -f kvm.conf && mv kvm.conf kvm.conf.bk || true
	test -f aba.conf && mv aba.conf aba.conf.bk || true
	rm -f ~/.aba.previous.backup
	rm -f ~/.aba.conf.created
	rm -f .aba.conf.seen
	rm -rf ~/.aba/cache ~/.aba/tmp ~/.aba/logs
	rm -rf ~/.aba/runner || sleep 1 && rm -rf ~/.aba/runner || true
	# Catalog downloads write into .index and do not create it.
	# Clear generated files. Keep the directory and its .gitignore.
	if [ -d .index ] && [ ! -L .index ]; then find .index -mindepth 1 ! -name .gitignore -delete; fi
	rm -f aba.conf ~/.aba.conf*

