import { Platform } from "react-native";

// The platform serif is available on Android. iOS needs an explicit family.
export const serif = Platform.OS === "ios" ? "Georgia" : "serif";
