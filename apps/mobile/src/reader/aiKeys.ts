import * as SecureStore from "expo-secure-store";
import type { AIProviderId } from "../shared/settings";

const KEY_OPENAI = "reader.ai.openai";
const KEY_ANTHROPIC = "reader.ai.anthropic";

function keyName(provider: AIProviderId): string {
  return provider === "anthropic" ? KEY_ANTHROPIC : KEY_OPENAI;
}

export async function getApiKey(provider: AIProviderId): Promise<string | null> {
  try {
    const value = await SecureStore.getItemAsync(keyName(provider));
    return value && value.trim() ? value.trim() : null;
  } catch {
    return null;
  }
}

export async function setApiKey(provider: AIProviderId, key: string): Promise<void> {
  const trimmed = key.trim();
  if (!trimmed) {
    await deleteApiKey(provider);
    return;
  }
  await SecureStore.setItemAsync(keyName(provider), trimmed);
}

export async function deleteApiKey(provider: AIProviderId): Promise<void> {
  try {
    await SecureStore.deleteItemAsync(keyName(provider));
  } catch {
    // Deleting a non-existent key is a no-op.
  }
}

export async function getConfiguredProviders(): Promise<Record<AIProviderId, boolean>> {
  const [openai, anthropic] = await Promise.all([getApiKey("openai"), getApiKey("anthropic")]);
  return { openai: !!openai, anthropic: !!anthropic };
}
