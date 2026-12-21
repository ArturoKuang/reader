import AsyncStorage from "@react-native-async-storage/async-storage";
import { useEffect, useRef, useState } from "react";
import { Pressable, StyleSheet, Text, TextInput, View } from "react-native";
import { STUDIO_KEY, studioOrigin, studioRequest } from "../reader/studioTutor";
import { useTheme } from "./ThemeContext";

export function StudioSettings() {
  const { palette } = useTheme();
  const [address, setAddress] = useState("");
  const [saved, setSaved] = useState("");
  const [status, setStatus] = useState("");
  const [pending, setPending] = useState(true);
  const active = useRef<AbortController | null>(null);
  useEffect(() => {
    let mounted = true;
    void AsyncStorage.getItem(STUDIO_KEY).then((value) => {
      if (mounted && value) { setAddress(value); setSaved(value); }
    }).catch(() => { if (mounted) setStatus("Can’t load the saved address."); })
      .finally(() => { if (mounted) setPending(false); });
    return () => { mounted = false; active.current?.abort(); };
  }, []);

  async function update(forget: boolean) {
    const origin = studioOrigin(address);
    if (!forget && !origin) {
      setStatus("Enter the full name, like studio.example.ts.net.");
      return;
    }
    const request = new AbortController();
    active.current = request;
    setPending(true);
    setStatus(forget ? "" : "Checking connection…");
    try {
      if (origin && !forget) {
        await studioRequest(origin, null, request.signal);
        if (request.signal.aborted) return;
        await AsyncStorage.setItem(STUDIO_KEY, origin);
        setAddress(origin);
        setSaved(origin);
        setStatus("Connected. Your Mac Studio is saved on this device.");
      } else {
        await AsyncStorage.removeItem(STUDIO_KEY);
        setAddress("");
        setSaved("");
        setStatus("Tutor disconnected.");
      }
    } catch (error) {
      setStatus(error instanceof Error ? error.message : "Couldn’t update the tutor connection.");
    } finally {
      if (!request.signal.aborted) setPending(false);
    }
  }

  return (
    <View style={[styles.section, { borderColor: palette.line }]}>
      <Text style={[styles.title, { color: palette.ink }]}>Mac Studio tutor</Text>
      <Text style={[styles.body, { color: palette.inkSecondary }]}>
        {saved ? "Connected address · " + saved : "Optional. Connect over Tailscale to ask about selected text."}
      </Text>
      <TextInput
        style={[styles.input, { color: palette.ink, backgroundColor: palette.paper, borderColor: palette.muted }]}
        accessibilityLabel="Mac Studio Tailscale name" placeholder="studio.example.ts.net" placeholderTextColor={palette.muted}
        value={address} editable={!pending} onChangeText={(text) => { setAddress(text); setStatus(""); }}
        autoCapitalize="none" autoCorrect={false} keyboardType="url" returnKeyType="done"
      />
      <View style={styles.row}>
        <Pressable disabled={pending} accessibilityRole="button" onPress={() => void update(false)} style={styles.button}>
          <Text style={[styles.action, { color: palette.accent }]}>Check &amp; save</Text>
        </Pressable>
        {saved ? <Pressable disabled={pending} accessibilityRole="button" onPress={() => void update(true)} style={styles.button}>
          <Text style={[styles.action, { color: palette.ink }]}>Disconnect</Text>
        </Pressable> : null}
      </View>
      {status ? <Text accessibilityLiveRegion="polite" style={[styles.body, { color: palette.ink }]}>{status}</Text> : null}
      <Text style={[styles.body, { color: palette.inkSecondary }]}>
        Only when you ask, the Mac forwards your question, the title, selected text, nearby lines and the last exchange to its AI provider.
      </Text>
    </View>
  );
}

const styles = StyleSheet.create({
  section: { gap: 8, paddingVertical: 20, borderBottomWidth: StyleSheet.hairlineWidth },
  title: { fontSize: 17, fontWeight: "600" },
  body: { fontSize: 14, lineHeight: 20 },
  input: { fontSize: 16, minHeight: 46, paddingHorizontal: 12, borderWidth: 1, borderRadius: 12 },
  row: { flexDirection: "row", gap: 22, flexWrap: "wrap" },
  button: { minHeight: 44, justifyContent: "center" },
  action: { fontSize: 16, fontWeight: "600" },
});
