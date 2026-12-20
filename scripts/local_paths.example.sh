# Example local tool paths for bash.
# Copy to local_paths.sh (gitignored), remove the # on the lines you need and
# change the paths. scripts/sim_questa.sh loads local_paths.sh itself.
# Setup guide: docs/verification-setup.md

# --- Questa (UVM tests) ----------------------------------------------------------
# export QUESTA_HOME=/opt/questasim
# export PATH="$QUESTA_HOME/bin:$PATH"
# Optional: Questa's UVM sources (uvm-1.1d matches the built-in mtiUvm library).
# export UVM_HOME="$QUESTA_HOME/verilog_src/uvm-1.1d"
# License, unless it is already set system-wide (use the variable your
# installation documents):
# export SALT_LICENSE_SERVER=/path/to/license.dat    # or port@server
