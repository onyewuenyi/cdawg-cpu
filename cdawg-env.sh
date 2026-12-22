# Source this for a macOS/Homebrew development shell:  source cdawg-env.sh
# (setup.sh is upstream's Linux flow and expects a full /opt/riscv install.)
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1
export WALLY="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
export RISCV="$WALLY/.toolchain"
export PATH="$WALLY/.toolchain/bin:$WALLY/bin:$PATH"
