import AsyncStorage from "@react-native-async-storage/async-storage";
import { useEffect, useRef, useState } from "react";
import { StyleSheet, Text, TextInput, View } from "react-native";
import { STUDIO_KEY, studioOrigin, studioRequest } from "../reader/studioTutor";
import { layout, PaperAction, SectionLabel, typeRamp } from "./Paper";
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
      <SectionLabel>Mac Studio tutor</SectionLabel>
      <Text style={[typeRamp.body, { color: palette.inkSecondary }]}>
        {saved ? "Connected address · " + saved : "Optional. Connect over Tailscale to ask about selected text."}
      </Text>
      <TextInput
        style={[styles.input, { color: palette.ink, borderBottomColor: palette.muted }]}
        accessibilityLabel="Mac Studio Tailscale name" placeholder="studio.example.ts.net" placeholderTextColor={palette.muted}
        value={address} editable={!pending} onChangeText={(text) => { setAddress(text); setStatus(""); }}
        autoCapitalize="none" autoCorrect={false} keyboardType="url" returnKeyType="done"
      />
      <View style={styles.row}>
        <PaperAction label="Check & save" icon="check" disabled={pending} onPress={() => void update(false)} />
        {saved ? <PaperAction label="Disconnect" color={palette.statusError}
          disabled={pending} onPress={() => void update(true)} /> : null}
      </View>
      {status ? <Text accessibilityLiveRegion="polite" style={[typeRamp.body, { color: palette.ink }]}>{status}</Text> : null}
      <Text style={[typeRamp.meta, { color: palette.inkSecondary }]}>
        Only when you ask, the Mac forwards your question, the title, selected text, nearby lines and the last exchange to its AI provider.
      </Text>
    </View>
  );
}

const styles = StyleSheet.create({
  section: { gap: 10, paddingVertical: layout.gutter, borderBottomWidth: layout.hairline },
  input: { ...typeRamp.body, minHeight: layout.target, paddingHorizontal: 0, borderBottomWidth: 1 },
  row: { flexDirection: "row", gap: layout.gutter, flexWrap: "wrap" },
});
