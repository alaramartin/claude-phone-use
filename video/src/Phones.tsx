import React from "react";

/** iPhone 16 Pro: a 402 x 874 pt screen with 55 pt corners, black bezel and a titanium edge. */
export const IPhone: React.FC<{ children: React.ReactNode; dark?: boolean; actionPress?: number; finger?: number }> = ({ children, dark, actionPress = 0, finger = 0 }) => {
  const W = 402, H = 874, bezel = 11, edge = 3.5;
  return (
    <div
      style={{
        position: "relative",
        width: W + 2 * (bezel + edge),
        height: H + 2 * (bezel + edge),
        borderRadius: 55 + bezel + edge,
        background: "linear-gradient(145deg, #8f8a83 0%, #c9c4bb 22%, #7d7871 50%, #bdb7ae 78%, #85807a 100%)",
        padding: edge,
        boxShadow: dark
          ? "0 30px 60px rgba(0,0,0,0.45), 0 4px 12px rgba(0,0,0,0.3)"
          : "0 28px 60px rgba(60,50,40,0.18), 0 3px 10px rgba(60,50,40,0.12)",
      }}
    >
      {/* side buttons */}
      {[
        { side: "left", top: 150, h: 30 },
        { side: "left", top: 210, h: 60 },
        { side: "left", top: 285, h: 60 },
        { side: "right", top: 250, h: 95 },
      ].map((b, i) => (
        <div
          key={i}
          style={{
            position: "absolute",
            [b.side]: -3 + (i === 0 ? actionPress * 2 : 0),
            top: b.top,
            width: 4,
            height: b.h,
            borderRadius: 2,
            background: "#9a958d",
          }}
        />
      ))}
      {finger > 0.001 && (
        <div
          style={{
            position: "absolute",
            left: -34 + actionPress * 4,
            top: 165 - 22,
            width: 44,
            height: 44,
            borderRadius: 22,
            background: "rgba(40,38,34,0.22)",
            border: "1.5px solid rgba(255,255,255,0.7)",
            opacity: finger,
          }}
        />
      )}
      <div style={{ width: "100%", height: "100%", borderRadius: 55 + bezel, background: "#0b0b0c", padding: bezel }}>
        <div style={{ position: "relative", width: W, height: H, borderRadius: 55, overflow: "hidden", background: "#fff" }}>
          {children}
          {/* Dynamic Island */}
          <div style={{ position: "absolute", left: (W - 125) / 2, top: 11, width: 125, height: 37, borderRadius: 20, background: "#000", zIndex: 100 }} />
        </div>
      </div>
    </div>
  );
};

/** Pixel-style Android phone: a 411 x 914 dp screen, flat black bezel, centred punch-hole camera. */
export const Pixel: React.FC<{ children: React.ReactNode; dark?: boolean }> = ({ children, dark }) => {
  const W = 411, H = 914, bezel = 10, edge = 4;
  return (
    <div
      style={{
        position: "relative",
        width: W + 2 * (bezel + edge),
        height: H + 2 * (bezel + edge),
        borderRadius: 44 + bezel + edge,
        background: "linear-gradient(145deg, #d9d6d0 0%, #f2efe9 30%, #cfcbc4 60%, #ebe7e0 100%)",
        padding: edge,
        boxShadow: dark
          ? "0 30px 60px rgba(0,0,0,0.45), 0 4px 12px rgba(0,0,0,0.3)"
          : "0 28px 60px rgba(60,50,40,0.18), 0 3px 10px rgba(60,50,40,0.12)",
      }}
    >
      {[
        { top: 200, h: 56 },
        { top: 290, h: 110 },
      ].map((b, i) => (
        <div key={i} style={{ position: "absolute", right: -3, top: b.top, width: 4, height: b.h, borderRadius: 2, background: "#c9c5be" }} />
      ))}
      <div style={{ width: "100%", height: "100%", borderRadius: 44 + bezel, background: "#0b0b0c", padding: bezel }}>
        <div style={{ position: "relative", width: W, height: H, borderRadius: 44, overflow: "hidden", background: "#fff" }}>
          {children}
          <div style={{ position: "absolute", left: W / 2 - 7, top: 13, width: 14, height: 14, borderRadius: 7, background: "#000", zIndex: 100 }} />
        </div>
      </div>
    </div>
  );
};
