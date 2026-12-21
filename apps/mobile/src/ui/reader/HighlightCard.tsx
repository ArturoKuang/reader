import { useState } from "react";
import { Keyboard, Pressable, StyleSheet, Text, TextInput, useWindowDimensions, View } from "react-native";
import Svg, { Path } from "react-native-svg";
import type { HighlightRecord, NoteRecord } from "../../contract/types";
import { Icon } from "../Icon";
import { layout, PaperAction, typeRamp } from "../Paper";
import { cardPalette, tokens } from "../tokens";
import { CardDetails, CardDisclosure } from "./PassageCard";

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
  onOpenNotebook?: () => void;
}

export function NoteTitle({ label, location, color, onOpen }: {
  label: string; location?: string; color: string; onOpen?: () => void;
}) {
  const { width, fontScale } = useWindowDimensions();
  // The full chapter stays visible in the reading bar. Favor the note link
  // over repeating a fragment of a long title on smaller screens.
  const showLocation = location && (location.length <= 9 || width / fontScale >= (onOpen ? 412 : 370));
  const title = (
    <>
      <Icon name="note" color={color} size={15} />
      <Text style={[styles.label, { color }]} numberOfLines={1}>
        {label}{showLocation ? <Text style={styles.location}> · {location}</Text> : null}
      </Text>
      {onOpen ? <Icon name="arrow" color={color} size={14} /> : null}
    </>
  );
  return onOpen ? (
    <Pressable testID="highlight-open-notebook" accessibilityRole="button" accessibilityLabel="Open note in Notebook"
      accessibilityHint={location} onPress={onOpen} style={styles.title}>{title}</Pressable>
  ) : <View style={styles.title}>{title}</View>;
}

function Swatches({ active, onColor, color }: { active: number; onColor: (id: number) => void; color: string }) {
  return (
    <View style={styles.swatches} accessibilityRole="radiogroup">
      {tokens.highlight.palette.map(({ id, name, hex }) => (
        <Pressable key={id} accessibilityRole="radio" accessibilityLabel={name}
          accessibilityState={{ checked: active === id }} testID={`highlight-color-${id}`}
          onPress={() => onColor(id)} style={styles.swatch}>
          <View style={[styles.dot, { backgroundColor: hex, borderColor: color }]} />
          {active === id ? (
            <Svg width={36} height={34} viewBox="0 0 36 34" style={styles.stroke} accessible={false}>
              <Path d="M26 5C14 -1 2 7 3 18S13 34 24 31C35 28 36 12 28 6Q21 1 15 3"
                stroke={color} strokeWidth={1.55} strokeLinecap="round" fill="none" />
            </Svg>
          ) : null}
        </Pressable>
      ))}
    </View>
  );
}

export function HighlightCard({
  paper, highlight, note, draft, onDraft, onColor, onSave, onRemove, onClose, onLookup, onShare, onAsk, onOpenNotebook,
}: HighlightCardProps) {
  const colors = cardPalette(paper);
  const [editing, setEditing] = useState(!note || draft !== note.body);
  const [more, setMore] = useState(false);
  const canLookUp = !note && !draft.trim();
  const removing = !draft.trim() && !!note;
  const location = highlight.page ? "p. " + highlight.page : highlight.section;
  const title = note?.ai ? note.provider || "AI note" : note || draft.trim() ? "My note" : "Highlight";

  function save() {
    Keyboard.dismiss();
    setMore(false);
    onSave();
    setEditing(removing);
  }

  return (
    <View testID="highlight-sheet">
      <View style={styles.row}>
        <NoteTitle label={title} location={location} color={colors.noteInk} onOpen={note && !editing ? onOpenNotebook : undefined} />
        {!editing ? (
          <PaperAction label="Edit" accessibilityLabel="Edit note" color={colors.noteInk}
            onPress={() => { setMore(false); setEditing(true); }} />
        ) : canLookUp ? (
          <PaperAction testID="highlight-lookup" label="Look up" accessibilityLabel="Look up word"
            color={colors.wordInk} onPress={onLookup} />
        ) : (
          <PaperAction testID="save-note" label={removing ? "Remove note" : "Save"}
            accessibilityLabel={removing ? "Remove note" : "Save note"} color={removing ? colors.error : colors.noteInk}
            onPress={save} />
        )}
        <CardDisclosure testID="highlight-more" label="More highlight actions" expanded={more} color={colors.noteInk}
          onPress={() => { Keyboard.dismiss(); setMore(!more); }} />
        <PaperAction testID="highlight-sheet-backdrop" label="Close highlight card" icon="close" iconOnly
          color={colors.noteInk} onPress={onClose} />
      </View>
      <CardDetails open={more}>
        <View style={[styles.actions, { borderColor: colors.noteEdge }]}>
          {!canLookUp ? (
            <PaperAction testID="highlight-lookup" label="Look up" accessibilityLabel="Look up word"
              color={colors.wordInk} onPress={onLookup} />
          ) : null}
          <PaperAction testID="highlight-ask" label="Ask" icon="spark" accessibilityLabel="Ask about this passage"
            color={colors.noteInk} onPress={onAsk} />
          <PaperAction testID="highlight-share-quote" label="Share" icon="share" accessibilityLabel="Copy or share quote"
            color={colors.noteInk} onPress={() => { setMore(false); onShare(); }} />
          <PaperAction testID="remove-highlight" label="Remove" icon="trash" accessibilityLabel="Remove highlight"
            color={colors.error} onPress={onRemove} />
        </View>
      </CardDetails>
      {editing ? (
        <>
          <TextInput
            testID="highlight-note-input"
            accessibilityLabel="Write a note"
            multiline
            autoFocus={!!note && note.body === draft}
            value={draft}
            onChangeText={onDraft}
            onFocus={() => setMore(false)}
            placeholder="Write a note…"
            placeholderTextColor={colors.muted}
            selectionColor={colors.noteInk}
            style={[styles.editor, { color: colors.noteInk, borderColor: colors.noteEdge }]}
          />
          <Swatches active={highlight.color} onColor={onColor} color={colors.noteInk} />
        </>
      ) : (
        <Text testID="highlight-note-body" selectable style={[typeRamp.note, { color: colors.noteInk }]}>
          {note?.body ?? draft}
        </Text>
      )}
    </View>
  );
}

const styles = StyleSheet.create({
  row: { flexDirection: "row", alignItems: "center", marginRight: -10 },
  title: { flex: 1, flexDirection: "row", alignItems: "center", gap: 5, minHeight: layout.target, marginRight: 6 },
  label: { ...typeRamp.meta, flexShrink: 1, fontWeight: "600" },
  location: { fontWeight: "400" },
  editor: {
    ...typeRamp.note, minHeight: 62, maxHeight: 180, textAlignVertical: "top", padding: 0, paddingBottom: 7,
    borderBottomWidth: layout.hairline,
  },
  actions: {
    flexDirection: "row", justifyContent: "space-between", alignItems: "center", flexWrap: "wrap",
    columnGap: 8, borderBottomWidth: layout.hairline, marginBottom: 8,
  },
  swatches: { flexDirection: "row", justifyContent: "space-between", flexWrap: "wrap", marginBottom: -8, marginTop: 3 },
  swatch: { height: layout.target, width: layout.target, alignItems: "center", justifyContent: "center" },
  stroke: { position: "absolute" },
  dot: { width: 21, height: 21, borderRadius: 11, borderWidth: layout.hairline },
});
