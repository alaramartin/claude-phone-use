# Opens this app's chat banner on the phone, each time the file "trigger"
# appears beside this script.
#
# It grabs first and looks second. The finger goes down on the banner and
# pulls it a little, which opens nothing and, while held, stops iOS from
# putting another banner in its place. A screenshot then has to show that the
# held banner is this app's (the character in its thumbnail). If it is, the
# pull carries on and the chat opens. If it is not, the finger lifts where it
# is and the banner springs back unopened.
#
# It touches the phone only once a screenshot shows this app's banner on
# screen, so the finger never comes down on an app with no banner over it.
#
# It also pinches the floating window down to its smallest size when the app
# says the window started out large ("trigger" then holds the word shrink).
# It finds the window in a screenshot first and pinches inside it.
#
# Run with --dry to look and report without ever touching the phone.
import asyncio, io, os, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import check

TRIGGER = os.path.join(HERE, "trigger")
DRY = "--dry" in sys.argv

os.environ["PYMOBILEDEVICE3_USERSPACE"] = "1"
from pymobiledevice3.cli.developer import core_device
from pymobiledevice3.remote.core_device.screen_capture_service import ScreenCaptureService

state = {"provider": None, "capture": None}
real_session = core_device.touch_session
real_sleep = asyncio.sleep


def session(provider, *args, **kwargs):
    state["provider"] = provider
    return real_session(provider, *args, **kwargs)


async def screenshot():
    if state["capture"] is None:
        service = ScreenCaptureService(state["provider"])
        await service.__aenter__()
        state["capture"] = (service, await service.active_display_unique_id())
    service, display = state["capture"]
    return (await service.capture_screenshot(display_unique_id=display))["image"]


async def press_home():
    usage_page, usage_code, hold = core_device.ButtonName.HOME.usage()
    async with core_device.IndigoHIDService(state["provider"]) as service:
        await core_device._send_button_press(service, usage_page, usage_code, core_device.ButtonState.PRESS, hold)


def point(x, y):
    """Phone points to the touch service's 0..65535 space."""
    return int(x / 402 * 65535), int(y / 874 * 65535)


async def move(service, tsid, x, y0, y1, seconds):
    steps = max(2, int(seconds / 0.016))
    for i in range(steps + 1):
        px, py = point(x, y0 + (y1 - y0) * i / steps)
        await service.send_touchscreen(core_device.TOUCHSCREEN_STATE_CONTACT, px, py, service_id=tsid)
        await real_sleep(seconds / steps)


async def keep_down(service, tsid, x, y):
    px, py = point(x, y)
    while True:
        await service.send_touchscreen(core_device.TOUCHSCREEN_STATE_CONTACT, px, py, service_id=tsid)
        await real_sleep(0.03)


async def shrink_window(service, tsid):
    """Pinch the floating window, found in a screenshot, to its smallest."""
    found, why = check.find_floating_window(await screenshot())
    if not found:
        print(f"no large floating window to pinch ({why})", flush=True)
        return
    x, y, side = found
    if DRY:
        print(f"dry run: floating window is {side:.0f} points at ({x:.0f}, {y:.0f}); touching nothing", flush=True)
        return
    print(f"floating window is {side:.0f} points at ({x:.0f}, {y:.0f}); pinching it smaller", flush=True)
    left, right = point(x - side * 0.24, y), point(x + side * 0.24, y)
    left_end, right_end = point(x - side * 0.03, y), point(x + side * 0.03, y)
    await service.multi_drag(
        [(left[0], left[1], left_end[0], left_end[1]), (right[0], right[1], right_end[0], right_end[1])],
        steps=30, duration=0.6, service_id=tsid)


async def act(service, *args, tsid, **kwargs):
    if state.pop("action", "open") == "shrink":
        await shrink_window(service, tsid)
    else:
        await open_banner(service, tsid=tsid)


async def open_banner(service, *args, tsid, **kwargs):
    """Grab the banner, look at it, then open it or let it go."""
    x, top, held, bottom = 200, 92, 114, 270
    started = time.time()
    await move(service, tsid, x, top, held, 0.15)
    holding = asyncio.ensure_future(keep_down(service, tsid, x, held))
    try:
        found, why = check.is_our_banner(await screenshot())
    finally:
        holding.cancel()
    if found:
        print(f"the held banner is ours (looked for {time.time() - started:.2f}s); opening it", flush=True)
        await move(service, tsid, x, held, bottom, 0.25)
        px, py = point(x, bottom)
        state["opened"] = True
    else:
        print(f"the held banner is not ours ({why}); letting go", flush=True)
        px, py = point(x, held)
    await service.send_touchscreen(core_device.TOUCHSCREEN_STATE_RELEASE, px, py, service_id=tsid)


async def sleep(seconds, *args, **kwargs):
    if seconds != 999:
        return await real_sleep(seconds, *args, **kwargs)
    if state.pop("opened", False):
        for _ in range(6):
            await real_sleep(0.4)
            found, why = check.is_our_chat(await screenshot())
            if found:
                break
        print("the chat is open" if found else f"couldn't see the chat after opening the banner ({why})", flush=True)
    while True:
        while not os.path.exists(TRIGGER):
            await real_sleep(0.02)
        await real_sleep(0.02)
        wanted = open(TRIGGER).read().strip()
        os.remove(TRIGGER)
        if wanted == "shrink":
            state["action"] = "shrink"
            return
        started = time.time()
        found, why = None, ""
        while not found and time.time() - started < 3:
            found, why = check.is_our_banner(await screenshot())
        if not found:
            print(f"our banner never showed ({why}); touching nothing", flush=True)
            continue
        if DRY:
            print(f"dry run: our banner showed after {time.time() - started:.2f}s; touching nothing", flush=True)
            continue
        return


core_device._do_drag = act
core_device.touch_session = session
asyncio.sleep = sleep
sys.stdin = io.StringIO("sleep 999\ndrag 0 0 0 0\n" * 400)
sys.argv = ["pymobiledevice3", "developer", "core-device", "universal-hid-service", "session"]
if os.path.exists(TRIGGER):
    os.remove(TRIGGER)
from pymobiledevice3.__main__ import main
main()
