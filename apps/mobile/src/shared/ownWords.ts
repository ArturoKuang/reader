/** Whatever the reader wrote is yellow, on every screen and in the page. */
export function ownWords(dark: boolean) {
  return dark
    ? { fill: "#3d3516", line: "#cfa836", ink: "#f6eabb", muted: "#cfc08a" }
    : { fill: "#fff2bd", line: "#efc441", ink: "#40360f", muted: "#6b5e20" };
}
