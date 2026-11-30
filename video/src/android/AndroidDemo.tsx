import React from "react";
import { useCurrentFrame } from "remotion";
import { loadFont } from "@remotion/google-fonts/Roboto";
import { ClaudeTap, CREAM, FPS, inControl, Mascot, mix, ORANGE, ramp, settle, Touch, typed, SLOW } from "../lib";
import { Pixel } from "../Phones";
import { Cue, keyCues, Look, LOOKS, Outro, Sounds, Stage } from "../Stage";

const { fontFamily } = loadFont("normal", { weights: ["400", "500"], subsets: ["latin"] });
const ROBOTO = fontFamily;

const W = 411;
const H = 914;
const TEXT = "#1A1B21";
const MUTED = "#44474F";

const INCOMING = "Are we still on for dinner at 7 tonight?";
const REPLY = "Yes, I'm in! See you then.";
const ASK1 = "reply to this";
const ASK2 = "send it";

export const T = {
  grab: 0.7,
  drag: 0.75,
  drop: 1.65,
  pill: 1.85,
  type1: 2.35,
  cps1: 18,
  enter1: 0,
  filled: 0,
  explain: 0,
  tapPill: 0,
  type2: 0,
  cps2: 16,
  enter2: 0,
  sent: 0,
  close: 0,
  walk: 0,
  home: 0,
  outro: 0,
  end: 0,
};
T.enter1 = T.type1 + ASK1.length / T.cps1 + 0.2;
T.filled = T.enter1 + 0.3;
T.explain = T.filled + 0.2;
T.tapPill = T.explain + 2.0;
T.type2 = T.tapPill + 0.5;
T.enter2 = T.type2 + ASK2.length / T.cps2 + 0.2;
T.sent = T.enter2 + 0.3;
T.close = T.sent + 1.2;
T.walk = 1000;
T.home = 1001;
T.outro = T.close + 0.75;
T.end = T.outro + 1.9;
export const ANDROID_SECONDS = T.end;

const CELL = 4.4;
const MW = 14 * CELL;
const MH = 9 * CELL;
const TARGET_Y = 596;
const LATER = ["I booked a table at Luca", "Outside, if it stays warm", "Running a bit late though", "Let me know!"].map((text, i) => ({ text, y: TARGET_Y + 44 * (i + 1) }));
const OUT_Y = TARGET_Y + 44 * 4;
const SHIFT = 48;
const HOME = { x: 324, y: 816 - MH };
const PERCH = { x: 236, y: TARGET_Y - MH + 1 };

const StatusBar: React.FC = () => (
  <div style={{ position: "absolute", left: 0, top: 0, width: W, height: 27, fontFamily: ROBOTO, zIndex: 20 }}>
    <div style={{ position: "absolute", left: 22, top: 6, fontSize: 14, color: TEXT, fontWeight: 500 }}>9:41</div>
    <svg style={{ position: "absolute", right: 20, top: 7 }} width={58} height={13} viewBox="0 0 58 13">
      <path d="M1 4.2a10.5 10.5 0 0 1 15 0L8.5 12z" fill={TEXT} />
      <path d="M21 12h12V0z" fill={TEXT} />
      <rect x={46} y={1} width={7} height={12} rx={1.4} fill={TEXT} />
      <rect x={48} y={0} width={3} height={1.5} fill={TEXT} />
    </svg>
  </div>
);

const Header: React.FC = () => (
  <div style={{ position: "absolute", left: 0, top: 0, width: W, height: 88, background: "#ECEEF5", fontFamily: ROBOTO }}>
    <svg style={{ position: "absolute", left: 17, top: 45 }} width={22} height={22} viewBox="0 0 24 24">
      <path d="M20 11H7.8l5.6-5.6L12 4l-8 8 8 8 1.4-1.4L7.8 13H20z" fill={TEXT} />
    </svg>
    <div style={{ position: "absolute", left: 60, top: 38, width: 36, height: 36, borderRadius: 18, background: "#5BB974", overflow: "hidden" }}>
      <svg width={36} height={36} viewBox="0 0 36 36">
        <circle cx={18} cy={14} r={6} fill="#fff" />
        <path d="M7 30c1.5-6 6-8.5 11-8.5s9.5 2.5 11 8.5" fill="#fff" />
      </svg>
    </div>
    <div style={{ position: "absolute", left: 109, top: 44, fontSize: 19, color: TEXT }}>555-1234</div>
    <svg style={{ position: "absolute", left: 324, top: 46 }} width={22} height={22} viewBox="0 0 24 24">
      <path d="M6.6 10.8c1.4 2.8 3.8 5.1 6.6 6.6l2.2-2.2c.3-.3.7-.4 1-.2 1.1.4 2.3.6 3.6.6.6 0 1 .4 1 1V20c0 .6-.4 1-1 1C10.6 21 3 13.4 3 4c0-.6.4-1 1-1h3.5c.6 0 1 .4 1 1 0 1.3.2 2.5.6 3.6.1.3 0 .7-.2 1z" fill={TEXT} />
    </svg>
    <svg style={{ position: "absolute", left: 372, top: 46 }} width={22} height={22} viewBox="0 0 24 24">
      {[5, 12, 19].map((y) => (
        <circle key={y} cx={12} cy={y} r={2} fill={TEXT} />
      ))}
    </svg>
  </div>
);

const Bubble: React.FC<{ text: string; out?: boolean; y: number; opacity?: number; dx?: number; first?: boolean; last?: boolean }> = ({
  text,
  out,
  y,
  opacity = 1,
  dx = 0,
  first = true,
  last = true,
}) => (
  <div
    style={{
      position: "absolute",
      top: y,
      [out ? "right" : "left"]: 8,
      boxSizing: "border-box",
      whiteSpace: "nowrap",
      borderRadius: out ? 20 : `${first ? 20 : 4}px 20px 20px ${last ? 20 : 4}px`,
      padding: "9px 16px",
      lineHeight: "22px",
      background: out ? "#DDE2F9" : "#F1F0F7",
      fontSize: 16.5,
      color: TEXT,
      fontFamily: ROBOTO,
      opacity,
      transform: `translateX(${dx}px)`,
    }}
  >
    {text}
  </div>
);

const Composer: React.FC<{ text: string }> = ({ text }) => (
  <div style={{ position: "absolute", left: 0, top: 818, width: W, height: 96, fontFamily: ROBOTO }}>
    <div style={{ position: "absolute", left: 8, top: 8, width: 331, height: 54, borderRadius: 27, background: "#F1F0F7" }}>
      <svg style={{ position: "absolute", left: 11, top: 15 }} width={24} height={24} viewBox="0 0 24 24">
        <circle cx={12} cy={12} r={9} stroke={MUTED} strokeWidth={1.8} fill="none" />
        <path d="M12 7.5v9M7.5 12h9" stroke={MUTED} strokeWidth={1.8} strokeLinecap="round" />
      </svg>
      <div style={{ position: "absolute", left: 51, top: 16, fontSize: 16.5, color: text ? TEXT : MUTED }}>{text || "Text message"}</div>
      <svg style={{ position: "absolute", left: text ? 293 : 247, top: 15 }} width={24} height={24} viewBox="0 0 24 24">
        <circle cx={12} cy={12} r={9} stroke={MUTED} strokeWidth={1.8} fill="none" />
        <circle cx={9} cy={10} r={1.2} fill={MUTED} />
        <circle cx={15} cy={10} r={1.2} fill={MUTED} />
        <path d="M8 14c1 1.6 2.4 2.4 4 2.4s3-.8 4-2.4" stroke={MUTED} strokeWidth={1.6} fill="none" strokeLinecap="round" />
      </svg>
      {!text && (
        <svg style={{ position: "absolute", left: 293, top: 15 }} width={24} height={24} viewBox="0 0 24 24">
          <rect x={3} y={3} width={13} height={13} rx={2} stroke={MUTED} strokeWidth={1.8} fill="none" />
          <path d="M5.5 13l3-3.5 2.5 2.5 1.5-1.5 2 2.5" stroke={MUTED} strokeWidth={1.4} fill="none" />
          <rect x={11} y={13} width={10} height={8} rx={1.6} stroke={MUTED} strokeWidth={1.8} fill="#F1F0F7" />
        </svg>
      )}
    </div>
    <div
      style={{
        position: "absolute",
        left: 348,
        top: 8,
        width: 54,
        height: 54,
        borderRadius: 27,
        background: text ? "#495D92" : "#FED6F9",
        display: "flex",
        flexDirection: "column",
        alignItems: "center",
        justifyContent: "center",
      }}
    >
      {text ? (
        <>
          <svg width={22} height={20} viewBox="0 0 24 22" style={{ marginTop: 2 }}>
            <path d="M2 2l20 9-20 9 3-9z M5 11h9" stroke="#fff" strokeWidth={1.8} fill="none" strokeLinejoin="round" />
          </svg>
          <div style={{ fontSize: 9, fontWeight: 500, color: "#fff", marginTop: 1, letterSpacing: 0.3 }}>SMS</div>
        </>
      ) : (
        <svg width={24} height={24} viewBox="0 0 24 24">
          {[
            [5, 9, 15],
            [9, 6, 18],
            [13, 4, 20],
            [17, 7, 17],
            [21, 10, 14],
          ].map(([x, a, b]) => (
            <path key={x} d={`M${x - 1.5} ${a}V${b}`} stroke="#3B0C38" strokeWidth={2} strokeLinecap="round" />
          ))}
        </svg>
      )}
    </div>
    <div style={{ position: "absolute", left: (W - 107) / 2, top: 81, width: 107, height: 4, borderRadius: 2, background: "#1F1F1F" }} />
  </div>
);

const KEY_ROWS = [
  ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
  ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
  ["z", "x", "c", "v", "b", "n", "m"],
];

/** Gboard, light. */
const Gboard: React.FC<{ down?: string }> = ({ down }) => {
  const key = (k: string, w = 35) => (
    <div
      key={k}
      style={{
        width: w,
        height: 46,
        borderRadius: 7,
        background: down === k ? "#D6DAE6" : "#FFFFFF",
        display: "flex",
        alignItems: "center",
        justifyContent: "center",
        fontSize: 21,
        color: TEXT,
      }}
    >
      {k}
    </div>
  );
  const special = (content: React.ReactNode, w: number, bg = "#D9DFF2", color = TEXT) => (
    <div style={{ width: w, height: 46, borderRadius: 7, background: bg, display: "flex", alignItems: "center", justifyContent: "center", color, fontSize: 14 }}>{content}</div>
  );
  return (
    <div style={{ position: "absolute", left: 0, bottom: 0, width: W, height: 290, background: "#EEF0F8", fontFamily: ROBOTO, paddingTop: 36 }}>
      {KEY_ROWS.map((r, i) => (
        <div key={i} style={{ display: "flex", justifyContent: "center", gap: 5, marginBottom: 9 }}>
          {i === 2 &&
            special(
              <svg width={18} height={18} viewBox="0 0 20 20">
                <path d="M10 3 3 10.5h4V17h6v-6.5h4z" fill="none" stroke={TEXT} strokeWidth={1.6} strokeLinejoin="round" />
              </svg>,
              52,
            )}
          {r.map((k) => key(k))}
          {i === 2 &&
            special(
              <svg width={22} height={16} viewBox="0 0 24 18">
                <path d="M8 2h13a1.5 1.5 0 0 1 1.5 1.5v11A1.5 1.5 0 0 1 21 16H8L1.5 9z" fill="none" stroke={TEXT} strokeWidth={1.6} strokeLinejoin="round" />
                <path d="M11 6l6 6M17 6l-6 6" stroke={TEXT} strokeWidth={1.6} strokeLinecap="round" />
              </svg>,
              52,
            )}
        </div>
      ))}
      <div style={{ display: "flex", justifyContent: "center", gap: 5 }}>
        {special("?123", 60)}
        {special(",", 35)}
        <div style={{ width: 168, height: 46, borderRadius: 7, background: down === " " ? "#D6DAE6" : "#fff" }} />
        {special(".", 35)}
        {special(
          <svg width={20} height={20} viewBox="0 0 24 24">
            <path d="M19 7v4H6.8l3.6-3.6L9 6l-6 6 6 6 1.4-1.4L6.8 13H21V7z" fill="#fff" />
          </svg>,
          60,
          down === "\n" ? "#3A4A78" : "#495D92",
        )}
      </div>
      <div style={{ position: "absolute", left: (W - 107) / 2, bottom: 9, width: 107, height: 4, borderRadius: 2, background: "#1F1F1F" }} />
    </div>
  );
};

const keyDown = (text: string, t: number, start: number, cps: number, enter: number) => {
  if (t >= enter - 0.05 && t < enter + 0.1) return "\n";
  if (t < start || t >= start + text.length / cps + 0.05) return undefined;
  const x = (t - start) * cps;
  const i = Math.floor(x);
  return x - i < 0.55 && i >= 1 ? text[i - 1] : undefined;
};

export const AndroidScreen: React.FC<{ t: number }> = ({ t }) => {
  // Character position: home, dragged to the message, carried up when the reply arrives, walked home.
  const dragP = ramp(t, T.drag, T.drop, (x) => x * x * (3 - 2 * x));
  const lift = settle(t, T.sent, 0.4) * SHIFT;
  const walkP = ramp(t, T.walk, T.home, (x) => x);
  let cx = mix(HOME.x, PERCH.x, dragP);
  let cy = mix(HOME.y, PERCH.y, dragP) - (dragP > 0 ? lift : 0);
  if (t >= T.walk) {
    cx = mix(PERCH.x, HOME.x, walkP);
    cy = mix(PERCH.y - SHIFT, HOME.y, walkP);
  }
  const held = t >= T.grab && t < T.drop + 0.05;
  const walking = (t >= T.drag && t < T.drop) || (t >= T.walk && t < T.home);
  const facingLeft = t < T.walk;
  const waving = t >= T.drop + 0.05 && t < T.pill + 0.5 && Math.floor((t - T.drop) / 0.2) % 2 === 0;

  const pillOpen = settle(t, T.pill, 0.35) * (1 - settle(t, T.close + 0.08, 0.3));
  const kb1 = settle(t, T.pill + 0.05, 0.32) * (1 - settle(t, T.enter1 + 0.05, 0.3));
  const kb2 = settle(t, T.tapPill + 0.1, 0.32) * (1 - settle(t, T.enter2 + 0.05, 0.3));
  const kb = Math.max(kb1, kb2);

  let field = "";
  if (t >= T.type1 && t < T.enter1) field = typed(ASK1, t, T.type1, T.cps1);
  if (t >= T.type2 && t < T.enter2) field = typed(ASK2, t, T.type2, T.cps2);
  const down = keyDown(ASK1, t, T.type1, T.cps1, T.enter1) ?? keyDown(ASK2, t, T.type2, T.cps2, T.enter2);

  const composer = t >= T.filled && t < T.sent ? REPLY : "";
  const sentP = settle(t, T.sent, 0.4);
  const explain = settle(t, T.explain, 0.3);
  const pillTop = cy - 46;
  const replyText = t >= T.sent ? "Sent." : "I typed “Yes, I'm in! See you then.” into the reply box. Say “send it” when you want it sent.";

  return (
    <div style={{ position: "absolute", inset: 0, background: "#F8F9FF", fontFamily: ROBOTO }}>
      <Header />
      <StatusBar />
      <Bubble text={INCOMING} y={TARGET_Y - sentP * SHIFT} last={false} />
      {LATER.map((m, i) => (
        <Bubble key={m.text} text={m.text} y={m.y - sentP * SHIFT} first={false} last={i === LATER.length - 1} />
      ))}
      {sentP > 0 && <Bubble text={REPLY} out y={OUT_Y + (1 - sentP) * 30} opacity={sentP} />}
      <Composer text={composer} />

      {/* The character and its shadow. */}
      <div style={{ position: "absolute", left: cx, top: cy, width: MW, height: MH + 8, zIndex: 30, transform: `translateY(${held ? -6 : 0}px)` }}>
        <div
          style={{
            position: "absolute",
            left: 6,
            top: MH + 2 + (held ? 6 : 0),
            width: MW - 12,
            height: 5,
            borderRadius: "50%",
            background: "rgba(150,152,162,0.45)",
            transform: `scale(${held ? 0.8 : 1})`,
          }}
        />
        <div style={{ transform: facingLeft ? "scaleX(-1)" : undefined }}>
          <Mascot cell={CELL} t={t} walking={walking} armUp={waving} />
        </div>
      </div>
      <div style={{ position: "absolute", inset: 0, zIndex: 45 }}>
        <Touch x={cx + MW / 2} y={cy + MH / 2 - (held ? 6 : 0)} on={ramp(t, T.grab - 0.15, T.grab) * (1 - ramp(t, T.drop, T.drop + 0.2))} />
      </div>

      {pillOpen > 0 && (
        <div style={{ position: "absolute", left: 0, top: 0, width: W, height: H, zIndex: 40, opacity: Math.min(1, pillOpen * 1.4) }}>
          <div
            style={{
              position: "absolute",
              left: 18,
              top: pillTop,
              width: 287,
              height: 38,
              borderRadius: 19,
              background: "#fff",
              border: `1px solid ${ORANGE}`,
              boxShadow: "0 2px 8px rgba(0,0,0,0.08)",
              display: "flex",
              alignItems: "center",
              paddingLeft: 13,
              fontSize: 15.5,
              transform: `scale(${mix(0.92, 1, pillOpen)})`,
            }}
          >
            {(kb > 0.5 || field) && <span style={{ width: 1.5, height: 18, background: "#495D92", order: field ? 1 : 0 }} />}
            <span style={{ color: field ? TEXT : "rgba(68,71,79,0.75)", whiteSpace: "nowrap" }}>{field || "Ask about “Are we still on…”"}</span>
            <div style={{ position: "absolute", right: 5, top: 4, width: 28, height: 28, borderRadius: 14, background: "#F0EEE6", display: "flex", alignItems: "center", justifyContent: "center" }}>
              <svg width={10} height={10} viewBox="0 0 10 10">
                <path d="M1.5 1.5l7 7M8.5 1.5l-7 7" stroke={TEXT} strokeWidth={1.6} strokeLinecap="round" />
              </svg>
            </div>
          </div>
          {explain > 0 && (
            <div
              style={{
                position: "absolute",
                left: 26,
                top: pillTop - 8,
                width: t >= T.sent ? undefined : 271,
                borderRadius: 14,
                background: CREAM,
                boxShadow: "0 2px 10px rgba(0,0,0,0.12)",
                padding: "9px 12px",
                fontSize: 14,
                lineHeight: 1.32,
                color: TEXT,
                opacity: explain,
                transform: `translateY(calc(-100% + ${(1 - explain) * 6}px))`,
              }}
            >
              {replyText}
            </div>
          )}
        </div>
      )}
      <div style={{ position: "absolute", inset: 0, zIndex: 45 }}>
        <Touch x={170} y={pillTop + 19} on={ramp(t, T.tapPill - 0.15, T.tapPill) * (1 - ramp(t, T.tapPill + 0.15, T.tapPill + 0.3))} />
        <Touch x={287} y={pillTop + 19} on={ramp(t, T.close - 0.15, T.close) * (1 - ramp(t, T.close + 0.15, T.close + 0.3))} />
      </div>

      <div style={{ position: "absolute", inset: 0, zIndex: 45 }}>
        <ClaudeTap x={190} y={853} since={t - T.filled} />
        <ClaudeTap x={375} y={853} since={t - T.sent + 0.2} />
      </div>

      {kb > 0 && (
        <div style={{ position: "absolute", left: 0, right: 0, bottom: 0, height: 290, zIndex: 50, transform: `translateY(${(1 - kb) * 300}px)` }}>
          <Gboard down={down} />
        </div>
      )}

      <Outro t={t} start={T.outro} font={ROBOTO} w={W} h={H} />
    </div>
  );
};

export const androidCues = (): Cue[] => [
  { t: T.grab, src: "tap", vol: 0.24 },
  ...keyCues(ASK1, T.type1, T.cps1),
  { t: T.enter1, src: "key" },
  { t: T.filled, src: "tap", vol: 0.2 },
  { t: T.tapPill, src: "tap" },
  ...keyCues(ASK2, T.type2, T.cps2),
  { t: T.enter2, src: "key" },
  { t: T.sent - 0.2, src: "tap", vol: 0.2 },
  { t: T.sent, src: "ding" },
  { t: T.close, src: "tap" },
];

export const AndroidDemo: React.FC<{ look: Look; at?: number }> = ({ look, at }) => {
  const frame = useCurrentFrame();
  const t = at ?? frame / FPS / SLOW;
  const control = inControl(t, [
    [T.enter1 + 0.05, T.filled + 0.45],
    [T.enter2 + 0.05, T.sent + 0.45],
  ]);
  return (
    <Stage look={look} control={control} t={t} font={ROBOTO}>
      <Pixel dark={LOOKS[look].dark}>
        <AndroidScreen t={t} />
      </Pixel>
      {at === undefined && <Sounds cues={androidCues().map((c) => ({ ...c, t: c.t * SLOW }))} />}
    </Stage>
  );
};
