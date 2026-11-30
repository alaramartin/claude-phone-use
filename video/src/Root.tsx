import React from "react";
import { Composition, Still } from "remotion";
import { FPS } from "./lib";
import { IOS_SECONDS, IOSDemo } from "./ios/IOSDemo";
import { ANDROID_SECONDS, AndroidDemo } from "./android/AndroidDemo";
import { Look } from "./Stage";

const LOOK_LIST: Look[] = ["paper", "dark", "clay"];

export const Root: React.FC = () => (
  <>
    {LOOK_LIST.map((look) => (
      <Composition key={look} id={`ios-${look}`} component={IOSDemo} defaultProps={{ look }} durationInFrames={Math.round(IOS_SECONDS * FPS)} fps={FPS} width={1920} height={1080} />
    ))}
    {LOOK_LIST.map((look) => (
      <Composition key={look} id={`android-${look}`} component={AndroidDemo} defaultProps={{ look }} durationInFrames={Math.round(ANDROID_SECONDS * FPS)} fps={FPS} width={1920} height={1080} />
    ))}
    {LOOK_LIST.map((look) => (
      <Still key={look} id={`still-ios-${look}`} component={IOSDemo} defaultProps={{ look, at: 6.5 }} width={1920} height={1080} />
    ))}
    {LOOK_LIST.map((look) => (
      <Still key={look} id={`still-android-${look}`} component={AndroidDemo} defaultProps={{ look, at: 4.6 }} width={1920} height={1080} />
    ))}
  </>
);
