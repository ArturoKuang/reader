// The tutor origin is intentionally independent of the sync host and its credentials.
export const STUDIO_KEY = "reader.tutor.studio";
export const QUESTION_LIMIT = 1200;

export function studioOrigin(input: string): string | null {
  const value = input.trim().toLowerCase().replace(/^https:\/\//, "").replace(/\/$/, "");
  const host = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.ts\.net(?::8443)?$/;
  if (!host.test(value)) return null;
  return "https://" + value.replace(/:8443$/, "") + ":8443";
}

export interface TutorPassage {
  bookTitle: string;
  locationLabel: string;
  quote: string;
  context: string;
  word?: string;
}

export interface TutorTurn { question: string; answer: string }

function excerpt(value: string, limit: number) {
  return Array.from(value.trim()).slice(0, limit).join("");
}

export function tutorPayload(passage: TutorPassage, question: string, last?: TutorTurn) {
  return {
    title: excerpt(passage.bookTitle, 180),
    location: excerpt(passage.locationLabel, 180),
    quote: excerpt(passage.quote, 3000),
    context: excerpt(passage.context, 4000),
    word: excerpt(passage.word ?? "", 100),
    question: excerpt(question, QUESTION_LIMIT),
    ...(last ? { previous: { question: excerpt(last.question, QUESTION_LIMIT), answer: excerpt(last.answer, 3000) } } : {}),
  };
}

type Transport = (url: string, init: RequestInit) => Promise<Pick<Response, "ok" | "status" | "json">>;
const send: Transport = async (url, init) => {
  const { fetch: nativeFetch } = await import("expo/fetch");
  return nativeFetch(url, init);
};

// A health check never transmits book data and never starts a model.
export async function studioRequest(
  address: string, payload: ReturnType<typeof tutorPayload> | null, signal: AbortSignal, transport: Transport = send,
): Promise<string> {
  const origin = studioOrigin(address);
  if (!origin) throw new Error("Enter the Mac Studio’s full Tailscale name in Settings.");
  const controller = new AbortController();
  const stop = () => controller.abort();
  if (signal.aborted) throw new Error("Stopped.");
  signal.addEventListener("abort", stop);
  const timeout = setTimeout(stop, payload ? 95000 : 8000);
  try {
    const response = await transport(origin + "/v1/reader-tutor/" + (payload ? "ask" : "health"), {
      method: payload ? "POST" : "GET",
      headers: { "Content-Type": "application/json", "X-Reader-Tutor": "1" },
      body: payload ? JSON.stringify(payload) : undefined,
      credentials: "omit", redirect: "error", signal: controller.signal,
    }).catch(() => null);
    if (signal.aborted) throw new Error("Stopped.");
    if (controller.signal.aborted || response?.status === 504) throw new Error("The Mac Studio took too long. Try again.");
    if (!response) throw new Error("Can’t reach the Mac Studio. Check Tailscale and the studio address.");
    if (response.status === 403) throw new Error("This Tailscale account cannot use the tutor.");
    if (response.status === 429) throw new Error("The tutor is busy. Try again in a moment.");
    if (!response.ok) throw new Error("The tutor is unavailable on the Mac Studio. Try again later.");
    const result = await response.json().catch(() => null);
    if (!payload && result?.service === "reader-tutor" && result?.version === 1) return "Connected";
    if (payload && typeof result?.answer === "string" && result.answer.trim() && result.answer.length <= 24000) {
      return result.answer.trim();
    }
    throw new Error("Unexpected reply. Check the tutor address in Settings.");
  } finally {
    clearTimeout(timeout);
    signal.removeEventListener("abort", stop);
  }
}
