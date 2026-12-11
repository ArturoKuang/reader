export type ReadingThemeOption = "original" | "paper" | "quiet" | "night";
export type ReadingFontOption = "original" | "serif" | "sans" | "charter" | "mono";
export type ReadingLineSpacing = "tight" | "comfortable" | "loose";
export type ReadingMarginOption = "narrow" | "normal" | "wide";
export type PdfLayoutOption = "continuous" | "single";
export type AIProviderId = "openai" | "anthropic";

export interface ReadingAppearance {
  theme: ReadingThemeOption;
  font: ReadingFontOption;
  /** Font scale multiplier for EPUB/Markdown (0.75 to 2.0, default 1.0). */
  fontScale: number;
  lineSpacing: ReadingLineSpacing;
  margins: ReadingMarginOption;
  justify: boolean;
  pdfLayout: PdfLayoutOption;
  /** PDF zoom multiplier (0.75 to 2.5, default 1.0). */
  pdfZoom: number;
}

export interface AppSettings {
  aiProvider: AIProviderId;
  openaiModel: string;
  anthropicModel: string;
  ttsRate: number;
  ttsFollowAlong: boolean;
  showSelectionSheet: boolean;
  appearance: ReadingAppearance;
}

export const DEFAULT_APPEARANCE: ReadingAppearance = {
  theme: "original",
  font: "original",
  fontScale: 1.0,
  lineSpacing: "comfortable",
  margins: "normal",
  justify: false,
  pdfLayout: "continuous",
  pdfZoom: 1.0,
};

export const DEFAULT_SETTINGS: AppSettings = {
  aiProvider: "openai",
  openaiModel: "gpt-4.1",
  anthropicModel: "claude-sonnet-4-5",
  ttsRate: 1.0,
  ttsFollowAlong: true,
  showSelectionSheet: true,
  appearance: DEFAULT_APPEARANCE,
};

export const SETTINGS_STORAGE_KEY = "reader.settings.v1";

export function clampFontScale(scale: number): number {
  if (!Number.isFinite(scale)) return 1.0;
  return Math.round(Math.min(2.0, Math.max(0.75, scale)) * 100) / 100;
}

export function clampPdfZoom(zoom: number): number {
  if (!Number.isFinite(zoom)) return 1.0;
  return Math.round(Math.min(2.5, Math.max(0.75, zoom)) * 100) / 100;
}

export function clampTtsRate(rate: number): number {
  if (!Number.isFinite(rate)) return 1.0;
  return Math.round(Math.min(2.0, Math.max(0.75, rate)) * 100) / 100;
}

export function lineHeightNumber(spacing: ReadingLineSpacing): number {
  switch (spacing) {
    case "tight":
      return 1.38;
    case "loose":
      return 1.88;
    default:
      return 1.62;
  }
}

export function marginPx(margins: ReadingMarginOption): number {
  switch (margins) {
    case "narrow":
      return 14;
    case "wide":
      return 34;
    default:
      return 22;
  }
}

export function fontCssStack(font: ReadingFontOption): string | null {
  switch (font) {
    case "serif":
      return "Georgia, 'New York', 'Iowan Old Style', 'Times New Roman', serif";
    case "sans":
      return "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', Roboto, sans-serif";
    case "charter":
      return "Charter, 'Bitstream Charter', Georgia, serif";
    case "mono":
      return "ui-monospace, 'SF Mono', Menlo, Consolas, monospace";
    default:
      return null;
  }
}

export function parseSettings(raw: string | null): AppSettings {
  if (!raw) return DEFAULT_SETTINGS;
  try {
    const data = JSON.parse(raw) as Partial<AppSettings>;
    const app: Partial<ReadingAppearance> =
      data.appearance && typeof data.appearance === "object" ? data.appearance : {};
    const theme: ReadingThemeOption =
      app.theme === "paper" || app.theme === "quiet" || app.theme === "night" || app.theme === "original"
        ? app.theme
        : DEFAULT_APPEARANCE.theme;
    const font: ReadingFontOption =
      app.font === "serif" || app.font === "sans" || app.font === "charter" || app.font === "mono" || app.font === "original"
        ? app.font
        : DEFAULT_APPEARANCE.font;
    const lineSpacing: ReadingLineSpacing =
      app.lineSpacing === "tight" || app.lineSpacing === "comfortable" || app.lineSpacing === "loose"
        ? app.lineSpacing
        : DEFAULT_APPEARANCE.lineSpacing;
    const margins: ReadingMarginOption =
      app.margins === "narrow" || app.margins === "normal" || app.margins === "wide"
        ? app.margins
        : DEFAULT_APPEARANCE.margins;
    const pdfLayout: PdfLayoutOption =
      app.pdfLayout === "single" || app.pdfLayout === "continuous" ? app.pdfLayout : DEFAULT_APPEARANCE.pdfLayout;
    return {
      aiProvider: data.aiProvider === "anthropic" ? "anthropic" : "openai",
      openaiModel: typeof data.openaiModel === "string" && data.openaiModel.trim() ? data.openaiModel.trim() : DEFAULT_SETTINGS.openaiModel,
      anthropicModel:
        typeof data.anthropicModel === "string" && data.anthropicModel.trim()
          ? data.anthropicModel.trim()
          : DEFAULT_SETTINGS.anthropicModel,
      ttsRate: typeof data.ttsRate === "number" ? clampTtsRate(data.ttsRate) : DEFAULT_SETTINGS.ttsRate,
      ttsFollowAlong: typeof data.ttsFollowAlong === "boolean" ? data.ttsFollowAlong : DEFAULT_SETTINGS.ttsFollowAlong,
      showSelectionSheet: typeof data.showSelectionSheet === "boolean" ? data.showSelectionSheet : DEFAULT_SETTINGS.showSelectionSheet,
      appearance: {
        theme,
        font,
        fontScale: typeof app.fontScale === "number" ? clampFontScale(app.fontScale) : DEFAULT_APPEARANCE.fontScale,
        lineSpacing,
        margins,
        justify: typeof app.justify === "boolean" ? app.justify : DEFAULT_APPEARANCE.justify,
        pdfLayout,
        pdfZoom: typeof app.pdfZoom === "number" ? clampPdfZoom(app.pdfZoom) : DEFAULT_APPEARANCE.pdfZoom,
      },
    };
  } catch {
    return DEFAULT_SETTINGS;
  }
}

export function serializeSettings(settings: AppSettings): string {
  return JSON.stringify(settings);
}
