# Opens this app's chat banner on the phone by holding it, each time the file
# "trigger" appears beside this script.
#
# It looks before it presses: a screenshot has to show this app's banner (the
# character in the banner's thumbnail) or nothing is touched. It looks again
# after: if what opened is not this app's chat, it presses the home button,
# which closes it, and touches nothing else.
#
# Run with --dry to look and report without ever touching the phone.
import asyncio, io, os, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import check

TRIGGER = os.path.join(HERE, "trigger")
DRY = "--dry" in sys.argv
X, Y = int(200 / 402 * 65535), int(100 / 874 * 65535)

os.environ["PYMOBILEDEVICE3_USERSPACE"] = "1"
from pymobiledevice3.cli.developer import core_device
from pymobiledevice3.remote.core_device.screen_capture_service import ScreenCaptureService

state = {"provider": None, "capture": None, "held": False}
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


async def sleep(seconds, *args, **kwargs):
    if seconds != 999:
        return await real_sleep(seconds, *args, **kwargs)
    if state["held"]:
        state["held"] = False
        await real_sleep(1.0)
        found, why = check.is_our_chat(await screenshot())
        if found:
            print("the chat is open", flush=True)
        else:
            print(f"what opened is not the chat ({why}); pressing home", flush=True)
            await press_home()
    while True:
        while not os.path.exists(TRIGGER):
            await real_sleep(0.02)
        os.remove(TRIGGER)
        started = time.time()
        found, why = None, ""
        while time.time() - started < 2.5 and not found:
            found, why = check.is_our_banner(await screenshot())
        looked = time.time() - started
        if not found:
            print(f"no banner of ours after {looked:.1f}s ({why}); touching nothing", flush=True)
            continue
        if DRY:
            print(f"our banner is up (seen after {looked:.2f}s); dry run, touching nothing", flush=True)
            continue
        print(f"our banner is up (seen after {looked:.2f}s); holding it", flush=True)
        state["held"] = True
        return


core_device.touch_session = session
asyncio.sleep = sleep
sys.stdin = io.StringIO(f"sleep 999\ndrag {X} {Y} {X} {Y} 14 0.7\n" * 400)
sys.argv = ["pymobiledevice3", "developer", "core-device", "universal-hid-service", "session"]
if os.path.exists(TRIGGER):
    os.remove(TRIGGER)
from pymobiledevice3.__main__ import main
main()
