import { isDevBuild } from "../shared/devFlags";

export type ViewerPerfMarkName = "open-to-first-render";

export interface ViewerPerfRecord {
  readonly mark: ViewerPerfMarkName;
  readonly format: "pdf" | "epub" | "markdown";
  readonly bookId: string;
  readonly durationMs: number;
  readonly pageCount?: number;
  readonly sectionCount?: number;
  readonly recordedAt: string;
}

const MAX_RECORDS = 100;
const records: ViewerPerfRecord[] = [];

export function formatViewerPerfLogLine(record: ViewerPerfRecord): string {
  return `[reader-perf] ${JSON.stringify(record)}`;
}

export function recordViewerPerfMark(record: ViewerPerfRecord): void {
  records.push(record);
  if (records.length > MAX_RECORDS) {
    records.splice(0, records.length - MAX_RECORDS);
  }
  if (isDevBuild()) {
    console.info(formatViewerPerfLogLine(record));
  }
}

export function recentViewerPerfMarks(): readonly ViewerPerfRecord[] {
  return records;
}

export function clearViewerPerfMarks(): void {
  records.length = 0;
}
