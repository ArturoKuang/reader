import { useState, type ReactNode } from "react";
import { Pressable, StyleSheet, Text, View, useWindowDimensions } from "react-native";
import type { Locator, WordRecord } from "../contract/types";
import type { LibraryBook } from "../library/catalog";
import { locationLabel } from "../notebook/items";
import { passageLocator } from "../shared/navigation";
import { ownWords } from "../shared/ownWords";
import type { WordFilterOption } from "../shared/words";
import { layout, PaperAction, typeRamp } from "./Paper";
import { Unfold } from "./CardMotion";
import { Icon } from "./Icon";
import { PronounceWord } from "./PronounceWord";
import { useTheme } from "./ThemeContext";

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

export function Quotation({ sentence, word, mark, ink }: { sentence: string; word: string; mark: string; ink: string }) {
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
  book, word, expanded, inNotebook = false, review, onToggle, onLearn, onRemove, onJump,
}: {
  book: LibraryBook;
  word: WordRecord;
  expanded: boolean;
  inNotebook?: boolean;
  review?: ReactNode;
  onToggle: () => void;
  onLearn: () => void;
  onRemove: () => void;
  onJump: (locator: Locator) => void;
}) {
  const { palette, isDark } = useTheme();
  const own = ownWords(isDark);
  const first = word.lookups[0];
  const { width, fontScale } = useWindowDimensions();
  const stacked = width / fontScale < 238;
  const where = word.lookups.length > 1 ? `${word.lookups.length} passages` : first ? locationLabel(first) : "";
  return (
    <View
      testID={inNotebook ? undefined : `words-row-${word.id}`}
      style={[styles.bubble, {
        borderColor: expanded ? own.line : palette.line, backgroundColor: palette.paper,
      }]}
    >
      <Pressable
        testID={inNotebook ? `notebook-item-${word.id}` : `words-expand-${word.id}`}
        accessibilityRole="button"
        accessibilityState={{ expanded }}
        accessibilityHint={expanded ? "Hide word details" : "Show saved passages and word actions"}
        onPress={onToggle}
        style={({ pressed }) => [styles.trigger, pressed && { opacity: 0.7 }]}
      >
        <View style={styles.heading}>
          <View style={styles.term}>
            <Text style={[typeRamp.heading, { color: palette.ink }]}>{word.word}</Text>
            {word.partOfSpeech ? <Text style={[typeRamp.folio, { color: palette.muted }]}>{word.partOfSpeech}</Text> : null}
          </View>
          {word.learned ? <Text accessibilityLabel="Learned" style={[typeRamp.label, { color: palette.ink }]}>✓</Text> : null}
          {where && !stacked ? <Text style={[styles.where, { color: palette.muted }]} numberOfLines={1}>{where}</Text> : null}
          <Icon name={expanded ? "up" : "down"} size={16} color={palette.ink} />
        </View>
        {where && stacked ? <Text style={[typeRamp.meta, { color: palette.muted }]}>{where}</Text> : null}
        {word.definition ? (
          <Text style={[styles.definition, { color: palette.inkSecondary }]} numberOfLines={expanded ? undefined : 2}>
            {word.definition}
          </Text>
        ) : null}
        {!inNotebook ? <Text style={[typeRamp.folio, { color: palette.muted }]} numberOfLines={1}>{book.title}</Text> : null}
      </Pressable>
      {review ? <View style={styles.review}>{review}</View> : null}
      <Unfold open={expanded} animateOnMount={false}>
        {expanded ? (
          <View style={styles.body}>
            <View style={[styles.actions, { borderTopColor: palette.line }]}>
              <PronounceWord word={word.word} pronunciation={word.pronunciation} color={palette.ink} />
              <PaperAction
                testID={inNotebook ? `notebook-word-learned-${word.id}` : `words-toggle-learned-${word.id}`}
                icon="check"
                color={palette.ink}
                selected={word.learned}
                label={word.learned ? "Learned" : "Mark learned"}
                accessibilityLabel={word.learned ? "Mark learning" : "Mark learned"}
                onPress={onLearn}
              />
            </View>
            {word.lookups.map((lookup) => {
              const locator = passageLocator(book.format, lookup.page, lookup.cfi);
              const location = locationLabel(lookup);
              const source = [lookup.section, lookup.page ? location : undefined].filter(Boolean).join(" · ");
              const sentence = lookup.sentence || [lookup.prefix, lookup.quote, lookup.suffix].join("");
              return (
                <View key={lookup.id} style={styles.passage}>
                  <View style={styles.sourceRow}>
                    <Text style={[typeRamp.kicker, styles.source, { color: palette.muted }]}>{source || book.title}</Text>
                    {locator ? (
                      <Pressable
                        testID={`word-source-${lookup.id}`}
                        accessibilityLabel={location ? `Open in book, ${location}` : "Open in book"}
                        accessibilityRole="button"
                        onPress={() => onJump(locator)}
                        style={styles.jump}
                      >
                        <Text style={[typeRamp.meta, { color: palette.ink }]}>Open in book</Text>
                        <Icon name="arrow" color={palette.ink} size={15} />
                      </Pressable>
                    ) : null}
                  </View>
                  {sentence ? (
                    <View style={[styles.quotation, { borderLeftColor: own.line }]}>
                      <Quotation sentence={sentence} word={lookup.quote || word.word} mark={own.fill} ink={palette.ink} />
                    </View>
                  ) : null}
                </View>
              );
            })}
            {word.explanation ? (
              <View style={styles.explanation}>
                <Icon name="spark" size={15} color={palette.rust} />
                <Text style={[styles.definition, { flex: 1, color: palette.ink }]}>{word.explanation}</Text>
              </View>
            ) : null}
            <View style={[styles.actions, { borderTopColor: palette.line }]}>
              <PaperAction
                testID={inNotebook ? `notebook-word-delete-${word.id}` : `words-delete-${word.id}`}
                label="Remove"
                accessibilityLabel={`Remove ${word.word}`}
                icon="trash"
                iconOnly
                color={palette.statusError}
                onPress={onRemove}
              />
              <PaperAction label="Close" icon="up" accessibilityLabel={`Close ${word.word}`} color={palette.ink} onPress={onToggle} />
            </View>
          </View>
        ) : null}
      </Unfold>
    </View>
  );
}

export function WordFilters({ filter, onChange, inNotebook }: {
  filter: WordFilterOption; onChange: (filter: WordFilterOption) => void; inNotebook?: boolean;
}) {
  const { palette } = useTheme();
  return (
    <View style={styles.filters} accessibilityRole="tablist">
      {(["all", "learning", "learned"] as const).map((item) => (
        <Pressable
          key={item}
          testID={inNotebook ? `notebook-word-filter-${item}` : `words-filter-${item}`}
          accessibilityRole="tab"
          accessibilityState={{ selected: filter === item }}
          onPress={() => onChange(item)}
          style={styles.filter}
        >
          <Text style={[typeRamp.label, {
            color: filter === item ? palette.accent : palette.muted, fontWeight: filter === item ? "700" : "400",
          }]}>{item === "all" ? "All" : item === "learning" ? "Learning" : "Learned"}</Text>
        </Pressable>
      ))}
    </View>
  );
}

const styles = StyleSheet.create({
  bubble: { marginHorizontal: layout.gutter - 6, marginTop: 8, borderRadius: 16, borderWidth: 1 },
  review: { paddingHorizontal: 14, paddingBottom: 3 },
  trigger: { paddingHorizontal: 14, paddingVertical: 10, gap: 3, minHeight: layout.target },
  heading: { flexDirection: "row", alignItems: "center", gap: 6 },
  term: { flex: 1, flexDirection: "row", flexWrap: "wrap", alignItems: "baseline", columnGap: 8 },
  where: { ...typeRamp.meta, maxWidth: "36%", fontVariant: ["tabular-nums"] },
  definition: { ...typeRamp.body, fontSize: 15, lineHeight: 21 },
  body: { paddingHorizontal: 14, paddingBottom: 2 },
  actions: {
    flexDirection: "row", alignItems: "center", justifyContent: "space-between",
    flexWrap: "wrap", borderTopWidth: layout.hairline, columnGap: layout.gap,
  },
  jump: { flexDirection: "row", alignItems: "center", gap: 5, minHeight: layout.target },
  explanation: { flexDirection: "row", gap: 7, marginVertical: 10 },
  passage: { marginBottom: layout.gap },
  sourceRow: { flexDirection: "row", flexWrap: "wrap", alignItems: "center", gap: 5, minHeight: 28 },
  source: { flexGrow: 1, flexBasis: 120 },
  quotation: { borderLeftWidth: 1.5, paddingLeft: 11 },
  quote: typeRamp.passage,
  filters: { flexDirection: "row", flexWrap: "wrap", columnGap: 14 },
  filter: { minHeight: layout.target, minWidth: layout.target, justifyContent: "center" },
});
