import Svg, { Path } from "react-native-svg";
import { useTheme } from "./ThemeContext";

const paths = {
  speaker: "M3 9h4l5-5v16l-5-5H3ZM16 8q4 4 0 8M19 5q7 7 0 14",
  spark: "M12 2Q13 11 22 12Q13 13 12 22Q11 13 2 12Q11 11 12 2Z",
  down: "M5 9l7 7 7-7",
  up: "M5 15l7-7 7 7",
  back: "M15 5l-7 7 7 7",
  next: "M9 5l7 7-7 7",
  add: "M12 4v16M4 12h16",
  minus: "M4 12h16",
  close: "M5 5l14 14M19 5L5 19",
  search: "M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0ZM15 15l6 6",
  notebook: "M5 4q0-1 1-1h13v18H6q-1 0-1-1ZM3 8h4M3 12h4M3 16h4M11 7h4",
  bookmark: "M6 4q0-1 1-1h10q1 0 1 1v17l-6-4-6 4Z",
  contents: "M8 6h13M8 12h10M8 18h13M3 6h.2M3 12h.2M3 18h.2",
  pace: "M3 7h6m4 0h8M3 12h10m4 0h4M3 17h5m4 0h6M11 4v6M15 9v6M10 14v6",
  listen: "M3 15v-3a9 9 0 0 1 18 0v3M3 14q0-1 1-1h3v7H5q-2 0-2-2ZM21 14q0-1-1-1h-3v7h2q2 0 2-2Z",
  play: "M7 4l12 8-12 8Z",
  pause: "M7 5h3v14H7ZM14 5h3v14h-3Z",
  note: "M4 16L17 3l4 4L8 20l-5 1ZM14 6l4 4M13 21h8",
  settings: "M3 7h4m6 0h8M7 7a3 3 0 1 1 6 0 3 3 0 1 1-6 0ZM3 17h8m6 0h4M11 17a3 3 0 1 1 6 0 3 3 0 1 1-6 0Z",
  words: "M12 6Q7 3 2 5v14q5-2 10 1 5-3 10-1V5q-5-2-10 1v14",
  rewind: "M4 9a9 9 0 1 1 0 7M4 4v5h5",
  forward: "M20 9a9 9 0 1 0 0 7M20 4v5h-5",
};

export function Icon({ name, size = 22, color, filled = false }: {
  name: keyof typeof paths; size?: number; color?: string; filled?: boolean;
}) {
  const { palette } = useTheme();
  const ink = color ?? palette.ink;
  return (
    <Svg width={size} height={size} viewBox="0 0 24 24" accessible={false}>
      <Path d={paths[name]} fill={filled ? ink : "none"} stroke={ink} strokeWidth={1.8}
        strokeLinecap="round" strokeLinejoin="round" />
    </Svg>
  );
}
