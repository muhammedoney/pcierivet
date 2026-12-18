# Keep named controller / PHY / PIO cells so mixed-mode Questa can probe
# LEDs and, when hierarchy survives, u_ctrl. Lab bitstream XDC is unchanged.
set_property KEEP_HIERARCHY true [get_cells u_ep]
set_property KEEP_HIERARCHY true [get_cells u_ep/u_ctrl]
set_property KEEP_HIERARCHY true [get_cells u_ep/u_phy]
set_property KEEP_HIERARCHY true [get_cells u_ep/g_pio64/u_pio]
