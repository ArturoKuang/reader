import { useRef, useState, type ComponentRef, type ReactNode } from "react";
import { Pressable, StyleSheet, Text, TextInput, View, type ScrollView } from "react-native";
import type { BookFileFormat } from "../../contract/bookIdentity";
import type { BookmarkRecord, MarkRecord, TocItem } from "../../contract/types";
import { isValidMarkKey } from "../../shared/marks";
import { layout, PaperAction, SectionLabel, typeRamp } from "../Paper";
import { PaperSheet } from "../PaperSheet";
import { Segments } from "../Segments";
import { useTheme } from "../ThemeContext";

type Tab = "contents" | "bookmarks" | "marks";
const TABS = [
  { id: "contents", label: "Contents" },
  { id: "bookmarks", label: "Bookmarks" },
  { id: "marks", label: "Marks" },
] as const;
const LOCAL_KEYS = ["a", "b", "c", "d", "e", "f"];
const GLOBAL_KEYS = ["A", "B", "C", "D"];

/** Every way to another place in the book, and to the places already left. */
export function ContentsSheet({
  format, page, pageCount, toc, here, bookmarks, localMarks, globalMarks, bookmarked,
  onJumpToc, onJumpPage, onFind, onToggleBookmark, onJumpBookmark, onDeleteBookmark, onSetMark, onJumpMark, onDeleteMark,
  onStepBack, onStepForward, onClose,
}: {
  format: BookFileFormat;
  page?: number;
  pageCount?: number;
  toc: readonly TocItem[];
  /** The heading the reader is under. */
  here?: string;
  bookmarks: readonly BookmarkRecord[];
  localMarks: readonly MarkRecord[];
  globalMarks: readonly MarkRecord[];
  /** This place has a bookmark. */
  bookmarked: boolean;
  onJumpToc: (item: TocItem) => void;
  onJumpPage: (page: number) => void;
  onFind: () => void;
  onToggleBookmark: () => void;
  onJumpBookmark: (bookmark: BookmarkRecord) => void;
  onDeleteBookmark: (id: string) => void;
  onSetMark: (key: string, label?: string) => void;
  onJumpMark: (mark: MarkRecord) => void;
  onDeleteMark: (mark: MarkRecord) => void;
  /** Absent when there is nowhere to go back or forward to. */
  onStepBack?: () => void;
  onStepForward?: () => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const [tab, setTab] = useState<Tab>("contents");
  const [pageInput, setPageInput] = useState("");
  const [markKey, setMarkKey] = useState("a");
  const [markLabel, setMarkLabel] = useState("");
  const scroll = useRef<ComponentRef<typeof ScrollView>>(null);
  const field = { placeholderTextColor: palette.muted, selectionColor: palette.accent, style: [styles.field, { backgroundColor: palette.subtle, color: palette.ink }] };

  function go(jump: () => void) {
    jump();
    onClose();
  }

  function submitPage() {
    const wanted = Number.parseInt(pageInput.trim(), 10);
    if (Number.isFinite(wanted) && wanted >= 1) go(() => onJumpPage(pageCount ? Math.min(pageCount, wanted) : wanted));
  }

  function submitMark() {
    if (!isValidMarkKey(markKey)) return;
    onSetMark(markKey, markLabel.trim() || undefined);
    setMarkLabel("");
  }

  const mark = (item: MarkRecord, name: string, detail?: string) => (
    <Place key={item.key} testID={`nav-mark-jump-${item.key}`} name={name} detail={detail} badge={item.key} onPress={() => go(() => onJumpMark(item))}>
      <PaperAction testID={`nav-mark-delete-${item.key}`} icon="trash" iconOnly color={palette.muted}
        label={`Remove ${item.isGlobal ? "global " : ""}mark ${item.key}`} onPress={() => onDeleteMark(item)} />
    </Place>
  );

  return (
    <PaperSheet name="nav" title="Contents" onClose={onClose} scrollRef={scroll}
      actions={<>
        <PaperAction testID="nav-toggle-bookmark" icon="bookmark" iconOnly filled={bookmarked} color={bookmarked ? palette.rust : palette.ink}
          label={bookmarked ? "Remove bookmark here" : "Bookmark this place"} onPress={onToggleBookmark} />
        <PaperAction testID="nav-find" icon="search" iconOnly color={palette.ink} label="Find in book" onPress={onFind} />
      </>}
      head={<Segments options={TABS} value={tab} testPrefix="nav-tab" onChange={setTab} />}
    >
      {tab === "contents" ? (
        <>
          {onStepBack || onStepForward ? (
            <View style={styles.history}>
              {onStepBack ? <PaperAction testID="reader-history-back" icon="back" label="Back to where you were" color={palette.ink} onPress={() => go(onStepBack)} /> : null}
              {onStepForward ? <PaperAction testID="reader-history-forward" icon="next" label="Forward" color={palette.ink} onPress={() => go(onStepForward)} /> : null}
            </View>
          ) : null}
          {format === "pdf" ? (
            <View style={styles.form}>
              <TextInput testID="nav-goto-page-input" accessibilityLabel="Go to page number" keyboardType="number-pad" returnKeyType="go"
                placeholder={pageCount ? `Go to page 1–${pageCount}` : "Go to page"} value={pageInput}
                onChangeText={setPageInput} onSubmitEditing={submitPage} {...field} />
              <PaperAction testID="nav-goto-page-submit" accessibilityLabel="Go to page" label="Go" disabled={!pageInput.trim()} onPress={submitPage} />
            </View>
          ) : null}
          {toc.length ? (
            <View style={styles.toc}>
              {toc.map((item) => {
                const at = item.id === here;
                return (
                  <Pressable key={item.id} testID={`nav-toc-${item.id}`} accessibilityRole="button" accessibilityState={{ selected: at }}
                    onPress={() => go(() => onJumpToc(item))}
                    // A long list opens at the chapter being read.
                    onLayout={at ? ({ nativeEvent: { layout: { y } } }) => { if (y > 280) scroll.current?.scrollTo({ y: y - 160, animated: false }); } : undefined}
                    style={({ pressed }) => [styles.chapter, { paddingLeft: 11 + Math.min(3, Math.max(0, item.level - 1)) * 16 }, pressed && { backgroundColor: palette.subtle }]}>
                    <Text numberOfLines={3} style={[typeRamp.passage, styles.name, item.level > 1 && styles.deeper, { color: at ? palette.rust : palette.ink }]}>{item.label}</Text>
                    {item.page !== undefined ? <Text style={[typeRamp.meta, styles.numbers, { color: palette.muted }]}>{item.page}</Text> : null}
                  </Pressable>
                );
              })}
            </View>
          ) : <Empty>{format === "pdf" ? "This PDF has no table of contents." : "This one has no chapters."}</Empty>}
        </>
      ) : null}

      {tab === "bookmarks" ? (
        bookmarks.length ? bookmarks.map((item) => (
          <Place key={item.id} testID={`nav-bookmark-${item.id}`} name={item.label}
            detail={item.page && item.label !== `Page ${item.page}` ? `Page ${item.page}` : item.section !== item.label ? item.section : undefined}
            onPress={() => go(() => onJumpBookmark(item))}>
            <PaperAction testID={`nav-bookmark-delete-${item.id}`} icon="trash" iconOnly color={palette.muted}
              label={`Remove bookmark ${item.label}`} onPress={() => onDeleteBookmark(item.id)} />
          </Place>
        )) : <Empty>Tap the ribbon above to bookmark {page ? `page ${page}` : "this place"}.</Empty>
      ) : null}

      {tab === "marks" ? (
        <>
          <Text style={[typeRamp.meta, { color: palette.muted }]}>Give this place a letter. Small letters stay in this book, capitals work from every book.</Text>
          <View style={styles.keys}>
            {[...LOCAL_KEYS, ...GLOBAL_KEYS].map((key) => {
              const on = markKey === key;
              return (
                <Pressable key={key} testID={`nav-mark-key-${key}`} accessibilityRole="button" accessibilityLabel={`Mark key ${key}`}
                  accessibilityState={{ selected: on }} onPress={() => setMarkKey(key)}
                  style={[styles.key, { backgroundColor: on ? palette.pill : palette.subtle }]}>
                  <Text style={[typeRamp.title, { color: on ? palette.ink : palette.muted }]}>{key}</Text>
                </Pressable>
              );
            })}
          </View>
          <View style={styles.form}>
            <TextInput testID="nav-mark-label-input" accessibilityLabel="Optional mark label" placeholder="A name for it, if you like"
              value={markLabel} onChangeText={setMarkLabel} {...field} />
            <PaperAction testID="nav-mark-set" label={`Set ${markKey}`} accessibilityLabel={`Set mark ${markKey}`} onPress={submitMark} />
          </View>
          {localMarks.length ? <SectionLabel>This book</SectionLabel> : null}
          {localMarks.map((item) => mark(item, item.label || spot(item) || "Saved place", item.label ? spot(item) : undefined))}
          {globalMarks.length ? <SectionLabel>Every book</SectionLabel> : null}
          {globalMarks.map((item) => mark(item, item.bookTitle || "Book", [item.label, spot(item)].filter(Boolean).join(" · ")))}
        </>
      ) : null}
    </PaperSheet>
  );
}

function spot({ page, section }: MarkRecord): string | undefined {
  return page ? `Page ${page}` : section;
}

/** Somewhere the reader saved, with what can be done to it. */
function Place({ name, detail, badge, testID, onPress, children }: {
  name: string; detail?: string; badge?: string; testID: string; onPress: () => void; children: ReactNode;
}) {
  const { palette } = useTheme();
  return (
    <View style={styles.place}>
      {badge ? <Text style={[typeRamp.title, styles.badge, { color: palette.rust }]}>{badge}</Text> : null}
      <Pressable testID={testID} accessibilityRole="button" onPress={onPress} style={({ pressed }) => [styles.placeMain, pressed && styles.pressed]}>
        <Text numberOfLines={2} style={[typeRamp.passage, { color: palette.ink }]}>{name}</Text>
        {detail ? <Text numberOfLines={1} style={[typeRamp.meta, { color: palette.muted }]}>{detail}</Text> : null}
      </Pressable>
      {children}
    </View>
  );
}

function Empty({ children }: { children: ReactNode }) {
  const { palette } = useTheme();
  return <Text style={[typeRamp.body, styles.empty, { color: palette.muted }]}>{children}</Text>;
}

const styles = StyleSheet.create({
  history: { flexDirection: "row", flexWrap: "wrap", columnGap: 14 },
  form: { flexDirection: "row", alignItems: "center", gap: layout.gap },
  field: { ...typeRamp.body, lineHeight: undefined, flex: 1, minHeight: layout.target, borderRadius: 10, paddingHorizontal: 13, paddingVertical: 6 },
  toc: { marginHorizontal: -11 },
  chapter: { flexDirection: "row", alignItems: "center", gap: 12, minHeight: 50, paddingVertical: 11, paddingRight: 11, borderRadius: 12 },
  name: { flex: 1, fontSize: 17, lineHeight: 23 },
  deeper: { fontSize: 15.5, lineHeight: 21 },
  numbers: { fontVariant: ["tabular-nums"] },
  place: { flexDirection: "row", alignItems: "center", gap: 10, minHeight: 52, marginRight: -10 },
  placeMain: { flex: 1, minHeight: 48, justifyContent: "center", gap: 1 },
  pressed: { opacity: 0.6 },
  badge: { minWidth: 20, textAlign: "center" },
  keys: { flexDirection: "row", flexWrap: "wrap", gap: 7 },
  key: { width: layout.target, height: layout.target, borderRadius: 12, alignItems: "center", justifyContent: "center" },
  empty: { paddingVertical: 10 },
});
