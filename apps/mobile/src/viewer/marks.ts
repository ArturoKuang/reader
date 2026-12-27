/// <reference lib="dom" />
/** Moves highlights along with their words while the page opens, without finding every quote again. */
export class MovingMarks {
  private start: { mark: HTMLElement; above: number }[] | null = null;
  private before: number[] = [];

  constructor(private readonly layer: HTMLElement) {}

  move(openings: { top: number; height: number }[], settled: boolean): void {
    if (settled) {
      this.start = null;
      return;
    }
    if (!this.start || this.before.length !== openings.length) {
      this.before = openings.map((opening) => opening.height);
      this.start = ([...this.layer.children] as HTMLElement[]).map((mark) => ({
        mark, above: openings.filter((opening) => opening.top <= parseFloat(mark.style.top) + 2).length,
      }));
      return;
    }
    const moved = [0];
    openings.forEach((opening, index) => moved.push(moved[index]! + opening.height - this.before[index]!));
    for (const { mark, above } of this.start) mark.style.transform = above ? `translateY(${moved[above]}px)` : "";
  }
}
