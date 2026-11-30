import React from "react";
import { useCurrentFrame } from "remotion";
import { ClaudeTap, FPS, inControl, mix, ramp, settle, Touch, typed, SLOW } from "../lib";
import { IPhone } from "../Phones";
import { Cue, keyCues, Look, LOOKS, Outro, Sounds, Stage } from "../Stage";
import { Banner, Card, Entry, HomeScreen, Keyboard, SETTINGS_ICON, SF, StatusBar, W, H } from "./Parts";
import { BATTERY_HEALTH_ROW_Y, BATTERY_ROW_Y, BatteryHealthPage, BatteryPage, SettingsHome } from "./Settings";
import { ASK_CONTROL, ControlCenter } from "./ControlCenter";

const QUESTION = "how do i check my battery health";
const ANSWER = "Open Settings, then Battery, then Battery Health. It shows how much charge your battery holds compared with when it was new.";
const STEPS = ["Open Settings", "Tap Battery", "Tap Battery Health"];

export const T = {
  swipe: 0.55,
  ccTap: 1.3,
  banner: 1.8,
  bannerTap: 2.45,
  open: 2.65,
  type: 3.2,
  cps: 28,
  send: 0,
  answer: 0,
  buttons: 0,
  doIt: 0,
  steps: 0,
  dismiss: 0,
  settings: 0,
  batteryTap: 0,
  batteryPush: 0,
  healthTap: 0,
  healthPush: 0,
  outro: 0,
  end: 0,
};
T.send = T.type + QUESTION.length / T.cps + 0.25;
T.answer = T.send + 0.35;
T.buttons = T.answer + 0.85;
T.doIt = T.buttons + 1.15;
T.steps = T.doIt + 0.25;
T.dismiss = T.steps + 0.9;
T.settings = T.dismiss + 0.35;
T.batteryTap = T.settings + 0.85;
T.batteryPush = T.batteryTap + 0.18;
T.healthTap = T.batteryPush + 0.85;
T.healthPush = T.healthTap + 0.18;
T.outro = T.healthPush + 1.7;
T.end = T.outro + 1.7;

export const IOS_SECONDS = T.end;

const words = (text: string, t: number, start: number, wps: number) => {
  const all = text.split(" ");
  const n = Math.max(0, Math.min(all.length, Math.floor((t - start) * wps)));
  return all.slice(0, n).join(" ");
};

const Push: React.FC<{ t: number; at: number; from: React.ReactNode; to: React.ReactNode }> = ({ t, at, from, to }) => {
  const p = settle(t, at, 0.42);
  if (p <= 0) return <>{from}</>;
  if (p >= 1) return <>{to}</>;
  return (
    <>
      <div style={{ position: "absolute", inset: 0, transform: `translateX(${-p * 0.3 * W}px)` }}>{from}</div>
      <div style={{ position: "absolute", inset: 0, background: `rgba(0,0,0,${0.08 * p})` }} />
      <div style={{ position: "absolute", inset: 0, transform: `translateX(${(1 - p) * W}px)`, boxShadow: "-6px 0 20px rgba(0,0,0,0.08)" }}>{to}</div>
    </>
  );
};

const press = (t: number, at: number) => ramp(t, at - 0.08, at) * (1 - ramp(t, at + 0.12, at + 0.4));

export const IOSScreen: React.FC<{ t: number }> = ({ t }) => {
  // Card state.
  const field = t < T.send ? typed(QUESTION, t, T.type, T.cps) : "";
  const entries: Entry[] = [];
  if (t >= T.send) {
    entries.push({ q: "How do I check my battery health", a: words(ANSWER, t, T.answer, 26), buttons: t >= T.buttons });
  }
  if (t >= T.doIt + 0.1) {
    const n = Math.max(0, Math.min(STEPS.length, Math.floor((t - T.steps) / 0.22) + 1));
    entries.push({ q: "Do it", a: t >= T.steps ? STEPS.slice(0, n).join("\n") : "", buttons: false });
  }

  const bannerIn = settle(t, T.banner, 0.5);
  const opened = settle(t, T.open, 0.45);
  const gone = settle(t, T.dismiss, 0.35);
  const dim = opened * (1 - gone);
  const kbUp = settle(t, T.open + 0.05, 0.4) * (1 - settle(t, T.send + 0.05, 0.35));
  const cardShow = opened * (1 - gone);

  // The key under the typed character, for a brief press.
  let down: string | undefined;
  if (t >= T.type && t < T.send - 0.2) {
    const i = Math.floor((t - T.type) * T.cps);
    const frac = (t - T.type) * T.cps - i;
    if (frac < 0.55) down = QUESTION[i - 1 >= 0 ? i - 1 : 0];
  }
  if (t >= T.send - 0.05 && t < T.send + 0.1) down = "\n";

  // Control Center: pulled down from the top right, closed by the shortcut.
  const swipeP = ramp(t, T.swipe, T.swipe + 0.4, (x) => 1 - (1 - x) * (1 - x));
  const cc = swipeP * (1 - settle(t, T.ccTap + 0.15, 0.3));
  const blur = Math.max(cc, dim);

  // Settings opens from its icon.
  const zoom = settle(t, T.settings, 0.5);
  const rect = {
    x: mix(SETTINGS_ICON.x - 32, 0, zoom),
    y: mix(SETTINGS_ICON.y - 32, 0, zoom),
    w: mix(64, W, zoom),
    h: mix(64, H, zoom),
  };

  return (
    <div style={{ position: "absolute", inset: 0, fontFamily: SF }}>
      <div style={{ position: "absolute", inset: 0, filter: blur > 0.01 ? `blur(${blur * 16}px)` : undefined, transform: blur > 0.01 ? `scale(${1 + 0.04 * blur})` : undefined }}>
        <HomeScreen />
      </div>
      {zoom < 0.6 && <StatusBar light />}
      {dim > 0 && <div style={{ position: "absolute", inset: 0, background: `rgba(0,0,0,${0.18 * dim})`, zIndex: 20 }} />}
      {cc > 0 && (
        <div style={{ position: "absolute", inset: 0, zIndex: 25, background: `rgba(30,28,26,${0.5 * cc})` }}>
          <div style={{ position: "absolute", inset: 0, opacity: cc, transform: `scale(${mix(0.9, 1, cc)})`, transformOrigin: "85% 0" }}>
            <ControlCenter pressed={press(t, T.ccTap)} />
          </div>
        </div>
      )}
      <div style={{ position: "absolute", inset: 0, zIndex: 60 }}>
        <Touch x={mix(350, 344, swipeP)} y={mix(16, 236, swipeP)} on={ramp(t, T.swipe - 0.12, T.swipe) * (1 - ramp(t, T.swipe + 0.38, T.swipe + 0.52))} />
        <Touch x={ASK_CONTROL.x} y={ASK_CONTROL.y} on={ramp(t, T.ccTap - 0.15, T.ccTap) * (1 - ramp(t, T.ccTap + 0.15, T.ccTap + 0.3))} />
        <ClaudeTap x={230} y={BATTERY_ROW_Y} since={t - T.batteryTap} />
        <ClaudeTap x={230} y={BATTERY_HEALTH_ROW_Y} since={t - T.healthTap} />
      </div>

      {bannerIn > 0 && opened < 1 && (
        <div style={{ position: "absolute", left: 0, top: mix(-90, 56, bannerIn), zIndex: 30, opacity: 1 - opened, transform: `scale(${1 - 0.03 * press(t, T.bannerTap + 0.1)})` }}>
          <Banner />
        </div>
      )}
      <div style={{ position: "absolute", inset: 0, zIndex: 60 }}>
        <Touch x={W / 2} y={89} on={ramp(t, T.bannerTap - 0.1, T.bannerTap) * (1 - ramp(t, T.bannerTap + 0.18, T.bannerTap + 0.35))} />
      </div>

      {cardShow > 0 && (
        <div
          style={{
            position: "absolute",
            left: 0,
            top: mix(56, 82, opened) - 30 * gone,
            width: W,
            zIndex: 40,
            opacity: cardShow,
            transform: `scale(${mix(0.95, 1, opened)})`,
            transformOrigin: "50% 0",
          }}
        >
          <Card field={field} entries={entries} t={t} pressDoIt={press(t, T.doIt)} />
        </div>
      )}
      <DoItTouch t={t} />

      {kbUp > 0 && (
        <div style={{ position: "absolute", left: 0, right: 0, bottom: 0, height: 290, zIndex: 45, transform: `translateY(${(1 - kbUp) * 300}px)` }}>
          <Keyboard down={down} />
        </div>
      )}

      {zoom > 0 && (
        <div
          style={{
            position: "absolute",
            left: rect.x,
            top: rect.y,
            width: rect.w,
            height: rect.h,
            borderRadius: mix(15, 55, zoom),
            overflow: "hidden",
            zIndex: 50,
            background: "#F2F2F7",
          }}
        >
          <div style={{ position: "absolute", left: 0, top: 0, width: W, height: H, transform: `scale(${rect.w / W}, ${rect.h / H})`, transformOrigin: "0 0", opacity: ramp(t, T.settings + 0.05, T.settings + 0.3) }}>
            <Push
              t={t}
              at={T.batteryPush}
              from={<SettingsHome pressed="Battery" pressAmt={press(t, T.batteryTap)} />}
              to={<Push t={t} at={T.healthPush} from={<BatteryPage pressed="Battery Health" pressAmt={press(t, T.healthTap)} />} to={<BatteryHealthPage />} />}
            />
          </div>
        </div>
      )}

      {zoom >= 0.6 && <StatusBar />}
      <Outro t={t} start={T.outro} font={SF} w={W} h={H} />
    </div>
  );
};

/** Where Do it sits in the card: just under the first answer. Measured from a still. */
export const DO_IT = { x: 108, y: 275 };

const DoItTouch: React.FC<{ t: number }> = ({ t }) => (
  <div style={{ position: "absolute", inset: 0, zIndex: 60, pointerEvents: "none" }}>
    <Touch x={DO_IT.x} y={DO_IT.y} on={ramp(t, T.doIt - 0.15, T.doIt) * (1 - ramp(t, T.doIt + 0.15, T.doIt + 0.35))} />
  </div>
);

export const iosCues = (): Cue[] => [
  { t: T.ccTap, src: "tap" },
  { t: T.bannerTap, src: "tap" },
  ...keyCues(QUESTION, T.type, T.cps),
  { t: T.send, src: "key" },
  { t: T.doIt, src: "tap" },
  { t: T.batteryTap, src: "tap", vol: 0.2 },
  { t: T.healthTap, src: "tap", vol: 0.2 },
  { t: T.healthPush + 0.35, src: "ding" },
];

export const IOSDemo: React.FC<{ look: Look; at?: number }> = ({ look, at }) => {
  const frame = useCurrentFrame();
  const t = at ?? frame / FPS / SLOW;
  const control = inControl(t, [[T.dismiss, T.healthPush + 0.7]]);
  return (
    <Stage look={look} control={control} t={t} font={SF}>
      <IPhone dark={LOOKS[look].dark}>
        <IOSScreen t={t} />
      </IPhone>
      {at === undefined && <Sounds cues={iosCues().map((c) => ({ ...c, t: c.t * SLOW }))} />}
    </Stage>
  );
};
