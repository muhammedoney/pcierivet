# Keep named controller / PHY / PIO cells so mixed-mode Questa can probe
# LEDs and, when hierarchy survives, u_ctrl. Lab bitstream XDC is unchanged.
set_property KEEP_HIERARCHY true [get_cells u_ep]
set_property KEEP_HIERARCHY true [get_cells u_ep/u_ctrl]
set_property KEEP_HIERARCHY true [get_cells u_ep/u_phy]
set_property KEEP_HIERARCHY true [get_cells u_ep/g_pio64/u_pio]

# The gate flow swaps the black-boxed pcie_phy_0 for its behavioral model, so
# its pins must keep their RTL meaning. Without this, opt_design pushes
# inverters into the IP netlist (phy_rst_n and phy_phystatus_rst flip polarity,
# an extra lopt pin appears) and the model is held in reset forever.
set_property DONT_TOUCH true [get_cells -hier -filter {REF_NAME == pcie_phy_0}]
