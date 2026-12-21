import { useMemo, useState } from "react";
import { Pressable, StyleSheet, Text, View } from "react-native";
import type { Locator, WordRecord } from "../contract/types";
import type { LibraryBook } from "../library/catalog";
import { locationLabel } from "../notebook/items";
import { passageLocator } from "../shared/navigation";
import { serif } from "./typography";
import { Unfold } from "./CardMotion";
import { Icon } from "./Icon";
import { PronounceWord } from "./PronounceWord";
import { useTheme } from "./ThemeContext";
import { cardPalette, tokens } from "./tokens";

export function useExpandedWords(initial?: Set<string>) {
  const [expanded, setExpanded] = useState(() => initial ?? new Set<string>());
  function toggle(id: string) {
    setExpanded((previous) => {
      const next = new Set(previous);
      if (next.has(id)) next.delete(id);
      else next.add(id);
      return next;
    });
  }
  return { expanded, toggle };
}

function Quotation({ sentence, word, mark, ink }: { sentence: string; word: string; mark: string; ink: string }) {
  const start = sentence.toLowerCase().indexOf(word.toLowerCase());
  const end = start + word.length;
  return (
    <Text style={[styles.quote, { color: ink }]}>
      {start < 0 ? sentence : (
        <>
          {sentence.slice(0, start)}
          <Text style={{ backgroundColor: mark, textDecorationLine: "underline" }}>{sentence.slice(start, end)}</Text>
          {sentence.slice(end)}
        </>
      )}
    </Text>
  );
}

/** A word always expands in its original list. Each saved occurrence has its own passage destination. */
export function WordBubble({
  book, word, expanded, inNotebook = false, onToggle, onLearn, onRemove, onJump,
}: {
  book: LibraryBook;
  word: WordRecord;
  expanded: boolean;
  inNotebook?: boolean;
  onToggle: () => void;
  onLearn: () => void;
  onRemove: () => void;
  onJump: (locator: Locator) => void;
}) {
  const { palette } = useTheme();
  const colors = useMemo(() => cardPalette(palette.paper), [palette.paper]);
  const first = word.lookups[0];
  const subtitle = [
    inNotebook ? "" : book.title, first ? locationLabel(first) : "",
    word.lookups.length > 1 ? `${word.lookups.length} passages` : "",
  ].filter(Boolean).join(" · ");
  const title = expanded ? colors.wordInk : colors.ink;
  return (
    <View
      testID={inNotebook ? undefined : `words-row-${word.id}`}
      style={[styles.bubble, {
        borderColor: expanded ? colors.wordEdge : palette.line,
        backgroundColor: expanded ? colors.word : palette.paper,
      }]}
    >
      <Pressable
        testID={inNotebook ? `notebook-item-${word.id}` : `words-expand-${word.id}`}
        accessibilityRole="button"
        accessibilityState={{ expanded }}
        accessibilityHint={expanded ? "Hide word details" : "Show saved passages and word actions"}
        onPress={onToggle}
        style={styles.trigger}
      >
        <View style={styles.heading}>
          <View style={styles.term}>
            <Text style={[styles.headword, { color: title }]}>{word.word}</Text>
            {word.partOfSpeech ? <Text style={[styles.pos, { color: colors.muted }]}>{word.partOfSpeech}</Text> : null}
            {word.learned ? <Text style={[styles.meta, { color: colors.noteInk }]}>Learned ✓</Text> : null}
          </View>
          <Icon name={expanded ? "up" : "down"} size={18} color={colors.wordInk} />
        </View>
        {word.definition ? (
          <Text style={[styles.definition, { color: colors.ink }]} numberOfLines={expanded ? undefined : 2}>{word.definition}</Text>
        ) : null}
        {subtitle ? <Text style={[styles.meta, { color: colors.muted }]} numberOfLines={1}>{subtitle}</Text> : null}
      </Pressable>
      <Unfold open={expanded} animateOnMount={false}>
        {expanded ? (
          <View style={styles.body}>
            <View style={[styles.actions, { borderTopColor: colors.wordEdge }]}>
              <PronounceWord word={word.word} pronunciation={word.pronunciation} color={colors.wordInk} />
              <Pressable
                testID={inNotebook ? `notebook-word-learned-${word.id}` : `words-toggle-learned-${word.id}`}
                accessibilityRole="button"
                onPress={onLearn}
                style={styles.button}
              >
                <Text style={[styles.label, { color: colors.wordInk }]}>{word.learned ? "Mark learning" : "Mark learned"}</Text>
              </Pressable>
            </View>
            {word.explanation ? <Text style={[styles.explanation, { color: colors.ink }]}>{word.explanation}</Text> : null}
            {word.lookups.map((lookup) => {
              const locator = passageLocator(book.format, lookup.page, lookup.cfi);
              const location = locationLabel(lookup);
              return (
                <View key={lookup.id} style={[styles.passage, { borderLeftColor: colors.wordEdge }]}>
                  {location ? <Text style={[styles.meta, { color: colors.muted }]}>{location}</Text> : null}
                  {lookup.sentence ? (
                    <Quotation sentence={lookup.sentence} word={word.word} mark={colors.wordMark} ink={colors.ink} />
                  ) : null}
                  {locator ? (
                    <Pressable
                      testID={`word-source-${lookup.id}`}
                      accessibilityLabel={location ? `Open in book, ${location}` : "Open in book"}
                      accessibilityRole="button"
                      onPress={() => onJump(locator)}
                      style={styles.button}
                    >
                      <Text style={[styles.label, { color: colors.wordInk }]}>Open in book</Text>
                      <Icon name="next" color={colors.wordInk} size={15} />
                    </Pressable>
                  ) : null}
                </View>
              );
            })}
            <View style={[styles.actions, { borderTopColor: palette.line }]}>
              <Pressable
                testID={inNotebook ? `notebook-word-delete-${word.id}` : `words-delete-${word.id}`}
                accessibilityRole="button"
                accessibilityLabel={`Remove ${word.word}`}
                onPress={onRemove}
                style={styles.button}
              >
                <Text style={[styles.label, { color: colors.error }]}>Remove</Text>
              </Pressable>
              <Pressable accessibilityRole="button" accessibilityLabel={`Close ${word.word}`} onPress={onToggle} style={styles.button}>
                <Text style={[styles.label, { color: colors.wordInk }]}>Close</Text>
                <Icon name="up" color={colors.wordInk} size={15} />
              </Pressable>
            </View>
          </View>
        ) : null}
      </Unfold>
    </View>
  );
}

const styles = StyleSheet.create({
  bubble: { marginHorizontal: 14, marginTop: 10, borderRadius: tokens.radius.card, borderWidth: 1 },
  trigger: { paddingHorizontal: 15, paddingVertical: 12, gap: 4, minHeight: tokens.touchTarget },
  heading: { flexDirection: "row", alignItems: "center", gap: 8 },
  term: { flex: 1, flexDirection: "row", flexWrap: "wrap", alignItems: "baseline", columnGap: 9 },
  headword: { maxWidth: "100%", fontSize: 23, fontFamily: serif, letterSpacing: -0.4 },
  pos: { fontSize: 15, fontFamily: serif, fontStyle: "italic" },
  meta: { fontSize: 13, fontWeight: "500", fontVariant: ["tabular-nums"] },
  definition: { fontSize: 15, lineHeight: 21 },
  body: { paddingHorizontal: 15, gap: 8, paddingBottom: 2 },
  actions: {
    flexDirection: "row", alignItems: "center", justifyContent: "space-between",
    flexWrap: "wrap", borderTopWidth: StyleSheet.hairlineWidth, columnGap: 12,
  },
  button: { flexDirection: "row", alignItems: "center", gap: 4, minHeight: tokens.touchTarget, alignSelf: "flex-start" },
  label: { fontSize: 14, fontWeight: "600" },
  explanation: { fontSize: 15, lineHeight: 21, marginBottom: 8 },
  passage: { borderLeftWidth: 2, paddingLeft: 12, gap: 4, marginBottom: 6 },
  quote: { fontFamily: serif, fontSize: 18, lineHeight: 25 },
});
