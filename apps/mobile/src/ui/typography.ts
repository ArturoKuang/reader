import { Platform } from "react-native";

const ios = Platform.OS === "ios";

/** Each platform's own serif: New York on an iPhone, Noto Serif on Android. */
export const serif = ios ? "ui-serif" : "serif";
export const mono = ios ? "Menlo" : "monospace";
/** Noto Serif has nothing between regular and bold, and Android rounds down. */
export const serifStrong = ios ? "600" : "700";
