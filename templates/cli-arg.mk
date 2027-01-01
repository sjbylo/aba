# A cluster field counts only when this make command set it.
# An inherited export is origin "environment". An empty assignment
# clears that value in the script. Omitting the argument would leave it.
cli_arg = $(if $(filter command line,$(origin $(1))),$($(1)),)
