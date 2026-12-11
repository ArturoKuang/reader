import {
  buildAskMessages,
  buildGroundedContext,
  buildLookupContextPrompt,
  parseAnthropicResponse,
  parseOpenAIResponse,
  type AskTurn,
  type BookContextSlice,
} from "../shared/aiPrompts";
import type { AIProviderId, AppSettings } from "../shared/settings";
import { getApiKey } from "./aiKeys";

export interface AskAIRequest {
  bookTitle: string;
  slices: readonly BookContextSlice[];
  currentPage?: number;
  currentSection?: string;
  question: string;
  focusQuote?: string;
  locationLabel?: string;
  history: readonly AskTurn[];
  settings: AppSettings;
  providerOverride?: AIProviderId;
  signal?: AbortSignal;
  fetchImpl?: typeof fetch;
}

export interface AskAIResult {
  answer: string;
  provider: AIProviderId;
  model: string;
  contextNote: string;
}

async function callProvider(input: {
  provider: AIProviderId;
  apiKey: string;
  model: string;
  system: string;
  messages: { role: "user" | "assistant"; content: string }[];
  maxTokens: number;
  signal?: AbortSignal;
  fetchImpl?: typeof fetch;
}): Promise<string> {
  const fetcher = input.fetchImpl ?? fetch;
  if (input.provider === "anthropic") {
    const response = await fetcher("https://api.anthropic.com/v1/messages", {
      method: "POST",
      headers: {
        "content-type": "application/json",
        "x-api-key": input.apiKey,
        "anthropic-version": "2023-06-01",
      },
      body: JSON.stringify({
        model: input.model,
        max_tokens: input.maxTokens,
        system: input.system,
        messages: input.messages,
      }),
      signal: input.signal,
    });
    const json = (await response.json().catch(() => null)) as unknown;
    if (!response.ok) {
      const errMsg =
        json && typeof json === "object" && "error" in json && typeof (json as { error?: { message?: string } }).error?.message === "string"
          ? (json as { error: { message: string } }).error.message
          : `Anthropic request failed (${response.status})`;
      throw new Error(errMsg);
    }
    return parseAnthropicResponse(json);
  }

  const response = await fetcher("https://api.openai.com/v1/chat/completions", {
    method: "POST",
    headers: {
      "content-type": "application/json",
      authorization: `Bearer ${input.apiKey}`,
    },
    body: JSON.stringify({
      model: input.model,
      max_tokens: input.maxTokens,
      messages: [{ role: "system", content: input.system }, ...input.messages],
    }),
    signal: input.signal,
  });
  const json = (await response.json().catch(() => null)) as unknown;
  if (!response.ok) {
    const errMsg =
      json && typeof json === "object" && "error" in json && typeof (json as { error?: { message?: string } }).error?.message === "string"
        ? (json as { error: { message: string } }).error.message
        : `OpenAI request failed (${response.status})`;
    throw new Error(errMsg);
  }
  return parseOpenAIResponse(json);
}

export async function askBookAI(request: AskAIRequest): Promise<AskAIResult> {
  const provider = request.providerOverride ?? request.settings.aiProvider;
  const apiKey = await getApiKey(provider);
  if (!apiKey) {
    const label = provider === "anthropic" ? "Anthropic" : "OpenAI";
    throw new Error(`Add your ${label} API key in Settings to use Ask AI.`);
  }
  const model = provider === "anthropic" ? request.settings.anthropicModel : request.settings.openaiModel;
  const { contextText, contextNote } = buildGroundedContext({
    bookTitle: request.bookTitle,
    slices: request.slices,
    currentPage: request.currentPage,
    currentSection: request.currentSection,
    question: request.question,
    focusQuote: request.focusQuote,
  });
  const { system, messages } = buildAskMessages({
    bookTitle: request.bookTitle,
    contextText,
    question: request.question,
    focusQuote: request.focusQuote,
    locationLabel: request.locationLabel,
    history: request.history,
  });
  const answer = await callProvider({
    provider,
    apiKey,
    model,
    system,
    messages,
    maxTokens: 1024,
    signal: request.signal,
    fetchImpl: request.fetchImpl,
  });
  return { answer, provider, model, contextNote };
}

export async function explainWordInContext(input: {
  word: string;
  sentence: string;
  bookTitle: string;
  locationLabel?: string;
  settings: AppSettings;
  signal?: AbortSignal;
  fetchImpl?: typeof fetch;
}): Promise<{ explanation: string; provider: AIProviderId } | null> {
  const primary = input.settings.aiProvider;
  const fallback: AIProviderId = primary === "openai" ? "anthropic" : "openai";
  let provider: AIProviderId | null = null;
  let apiKey = await getApiKey(primary);
  if (apiKey) {
    provider = primary;
  } else {
    apiKey = await getApiKey(fallback);
    if (apiKey) provider = fallback;
  }
  if (!provider || !apiKey) return null;
  const model = provider === "anthropic" ? input.settings.anthropicModel : input.settings.openaiModel;
  const { system, prompt } = buildLookupContextPrompt(input);
  const explanation = await callProvider({
    provider,
    apiKey,
    model,
    system,
    messages: [{ role: "user", content: prompt }],
    maxTokens: 180,
    signal: input.signal,
    fetchImpl: input.fetchImpl,
  });
  return { explanation, provider };
}
