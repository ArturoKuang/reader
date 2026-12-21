import { useState } from "react";
import { Keyboard, Pressable, StyleSheet, Text, TextInput, View } from "react-native";
import type { HighlightRecord, NoteRecord } from "../../contract/types";
import { Icon } from "../Icon";
import { cardPalette, tokens } from "../tokens";
import { serif } from "../typography";

interface HighlightCardProps {
  paper: string;
  highlight: HighlightRecord;
  note?: NoteRecord;
  draft: string;
  onDraft: (body: string) => void;
  onColor: (id: number) => void;
  onSave: () => void;
  onRemove: () => void;
  onClose: () => void;
  onLookup: () => void;
  onShare: () => void;
  onAsk: () => void;
}

export function HighlightCard({
  paper, highlight, note, draft, onDraft, onColor, onSave, onRemove, onClose, onLookup, onShare, onAsk,
}: HighlightCardProps) {
  const colors = cardPalette(paper);
  const [editing, setEditing] = useState(!note || draft !== note.body);
  const removeNote = !draft.trim() && !!note;
  const canSave = !!draft.trim() || removeNote;
  const location = highlight.page ? "p. " + highlight.page : highlight.section;
  const ink = { color: colors.noteInk };

  return (
    <View testID="highlight-sheet">
      <View style={styles.row}>
        <Icon name="note" color={colors.noteInk} size={17} />
        <Text style={[styles.label, ink]} numberOfLines={1}>{note?.ai ? note.provider || "AI note" : note ? "My note" : "Highlight"}</Text>
        <Text style={[styles.location, { color: colors.muted }]} numberOfLines={1}>{location}</Text>
        {!editing ? (
          <Pressable accessibilityRole="button" accessibilityLabel="Edit note" style={styles.button}
            onPress={() => setEditing(true)}>
            <Text style={[styles.label, ink]}>Edit</Text>
          </Pressable>
        ) : null}
        <Pressable testID="highlight-sheet-backdrop" accessibilityRole="button" style={styles.button}
          accessibilityLabel="Close highlight card" onPress={onClose}>
          <Icon name="close" size={18} color={colors.noteInk} />
        </Pressable>
      </View>
      {editing ? (
        <>
          <Text numberOfLines={2} style={[styles.quote, { color: colors.ink }]}>“{highlight.quote}”</Text>
          <TextInput
            testID="highlight-note-input"
            accessibilityLabel="Write a note"
            multiline
            autoFocus={!!note && note.body === draft}
            value={draft}
            onChangeText={onDraft}
            placeholder="Write a note…"
            placeholderTextColor={colors.muted}
            style={[ink, styles.editor, { borderColor: colors.noteEdge, backgroundColor: paper }]}
          />
        </>
      ) : (
        <Text testID="highlight-note-body" selectable style={[styles.note, ink]}>{note?.body ?? draft}</Text>
      )}
      {editing ? (
        <View style={styles.actions}>
          {tokens.highlight.palette.map(({ id, name, hex }) => (
            <Pressable key={id} accessibilityRole="button" accessibilityLabel={name}
              accessibilityState={{ selected: highlight.color === id }} testID={`highlight-color-${id}`}
              onPress={() => onColor(id)} style={styles.button}>
              <View style={[styles.ring, highlight.color === id && { borderColor: colors.noteInk }]}>
                <View style={[styles.dot, { backgroundColor: hex }]} />
              </View>
            </Pressable>
          ))}
          <Pressable testID="save-note" accessibilityRole="button" accessibilityLabel={removeNote ? "Remove note" : "Save note"} disabled={!canSave}
            onPress={() => {
              Keyboard.dismiss();
              onSave();
              setEditing(removeNote);
            }}
            style={[styles.save, { borderColor: colors.noteEdge, backgroundColor: canSave && !removeNote ? colors.noteInk : colors.note }]}>
            <Text style={[styles.label, { color: removeNote ? colors.error : canSave ? colors.note : colors.muted }]}>
              {removeNote ? "Remove note" : "Save note"}
            </Text>
          </Pressable>
        </View>
      ) : null}
      <View style={[styles.actions, { borderTopWidth: StyleSheet.hairlineWidth, borderColor: colors.noteEdge }]}>
        <Pressable testID="highlight-lookup" accessibilityRole="button" accessibilityLabel="Look up word"
          onPress={onLookup} style={styles.button}>
          <Text style={[styles.label, { color: colors.wordInk }]}>Look Up</Text>
        </Pressable>
        <Pressable testID="highlight-ask" accessibilityRole="button" accessibilityLabel="Ask about this passage"
          onPress={onAsk} style={styles.button}>
          <Text style={[styles.label, ink]}>Ask</Text>
        </Pressable>
        <Pressable testID="highlight-share-quote" accessibilityRole="button" accessibilityLabel="Copy or share quote"
          onPress={onShare} style={styles.button}>
          <Text style={[styles.label, ink]}>Share</Text>
        </Pressable>
        <Pressable testID="remove-highlight" accessibilityRole="button" accessibilityLabel="Remove highlight"
          onPress={onRemove} style={styles.button}>
          <Text style={[styles.label, { color: colors.error }]}>Remove</Text>
        </Pressable>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  row: { flexDirection: "row", alignItems: "center", gap: 6, marginRight: -9 },
  label: { fontSize: 14, fontWeight: "600" },
  location: { fontSize: 13, flex: 1 },
  button: { minHeight: tokens.touchTarget, minWidth: tokens.touchTarget, alignItems: "center", justifyContent: "center" },
  quote: { fontFamily: serif, fontSize: 18, lineHeight: 24, marginBottom: 8 },
  note: { fontFamily: serif, fontSize: 20, fontStyle: "italic", lineHeight: 27, marginTop: 8, marginBottom: 14 },
  editor: { fontFamily: serif, fontStyle: "italic", borderWidth: 1, borderRadius: 9, fontSize: 19, padding: 10, minHeight: 68, maxHeight: 160, textAlignVertical: "top" },
  actions: { flexDirection: "row", justifyContent: "space-between", alignItems: "center", flexWrap: "wrap" },
  ring: { padding: 3, borderRadius: 18, borderWidth: 2, borderColor: "transparent" },
  dot: { width: 23, height: 23, borderRadius: 12 },
  save: { minHeight: tokens.touchTarget, justifyContent: "center", alignItems: "center", width: "100%", borderWidth: 1, borderRadius: 10, paddingHorizontal: 12, marginBottom: 9 },
});
