# build_app.py - build the board program (h2d_board.elf) from the hardware file.
#
# Run from the repo folder, after vivado/build.tcl:
#   vitis -s vitis/build_app.py
#
# Makes, inside build/vitis_ws:
#   1. platform "hil_platform" from build/design_1_wrapper.xsa (standalone, ARM core 0, lwIP)
#   2. app "h2d_board" that compiles h2d_board.c and h2d_protocol.c straight from this folder

import os
import sys
import vitis

# Find the repo from where this file is, so the repo can be in any folder.
HERE = os.path.dirname(os.path.abspath(globals().get("__file__", sys.argv[0])))
if not os.path.isfile(os.path.join(HERE, "h2d_board.c")):
    HERE = os.path.join(os.getcwd(), "vitis")      # fallback: started from the repo folder
if not os.path.isfile(os.path.join(HERE, "h2d_board.c")):
    raise SystemExit("STOP: run this from the repo folder: vitis -s vitis/build_app.py")
HERE = HERE.replace("\\", "/")
REPO = os.path.dirname(HERE)

WS       = f"{REPO}/build/vitis_ws"
XSA      = f"{REPO}/build/design_1_wrapper.xsa"
PLATFORM = "hil_platform"
DOMAIN   = "standalone_ps7_cortexa9_0"
APP      = "h2d_board"

if not os.path.isfile(XSA):
    raise SystemExit(f"STOP: {XSA} not found - run vivado/build.tcl first")
if os.path.exists(WS):
    raise SystemExit(f"STOP: {WS} already exists - delete it, then run this again")

client = vitis.create_client()
client.set_workspace(path=WS)

# ---- 1. platform ----
platform = client.create_platform_component(
    name=PLATFORM, hw_design=XSA, os="standalone",
    cpu="ps7_cortexa9_0", domain_name=DOMAIN)
domain = platform.get_domain(name=DOMAIN)
domain.set_lib(lib_name="lwip220")

# Same library settings as the version that was tested on the board.
SETTINGS = [
    ("lwip220",  "lwip220_api_mode",                 "RAW_API"),
    ("lwip220",  "lwip220_dhcp",                     "true"),
    ("lwip220",  "lwip220_lwip_dhcp_does_acd_check", "true"),
    ("lwip220",  "lwip220_ipv6_enable",              "false"),
    ("lwip220",  "lwip220_pbuf_pool_size",           "2048"),
    ("xiltimer", "XILTIMER_en_interval_timer",       "true"),
]
for lib, param, value in SETTINGS:
    domain.set_config(option="lib", param=param, value=value, lib_name=lib)
platform.build()
print("BUILD_APP: platform built")

# ---- 2. app ----
XPFM = f"{WS}/{PLATFORM}/export/{PLATFORM}/{PLATFORM}.xpfm"
app = client.create_app_component(name=APP, platform=XPFM, domain=DOMAIN,
                                  template="empty_application")

# Tell the app where our C files are, which libraries to link, and to optimise for speed.
cfg = f"{WS}/{APP}/src/UserConfig.cmake"
with open(cfg, "r", encoding="utf-8") as f:
    text = f.read()
PATCHES = [
    ("set(USER_INCLUDE_DIRECTORIES\n)",
     f'set(USER_INCLUDE_DIRECTORIES\n"{HERE}"\n)'),
    ("set(USER_COMPILE_SOURCES\n)",
     f'set(USER_COMPILE_SOURCES\n"{HERE}/h2d_board.c"\n"{HERE}/h2d_protocol.c"\n)'),
    ("set(USER_LINK_LIBRARIES\n)",
     "set(USER_LINK_LIBRARIES\nlwip220\nxiltimer\n)"),
    ("set(USER_COMPILE_OPTIMIZATION_LEVEL -O0)",
     "set(USER_COMPILE_OPTIMIZATION_LEVEL -O2)"),
]
for old, new in PATCHES:
    found = text.count(old)
    if found != 1:
        raise SystemExit(f"STOP: {old!r} found {found} times in UserConfig.cmake, expected 1")
    text = text.replace(old, new)
with open(cfg, "w", encoding="utf-8") as f:
    f.write(text)

app.build()
ELF = f"{WS}/{APP}/build/{APP}.elf"
if not os.path.isfile(ELF):
    raise SystemExit("STOP: the app did not build - read the messages above")
print(f"BUILD_APP: DONE - {ELF}")

vitis.dispose()
