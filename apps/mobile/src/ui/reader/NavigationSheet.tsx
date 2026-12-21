import { layout, PaperAction, SectionLabel, typeRamp } from "../Paper";
import type { BookFileFormat } from "../../contract/bookIdentity";
import { useState } from "react";
import { KeyboardAvoidingView, Platform, Pressable, ScrollView, StyleSheet, Text, TextInput, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { BookmarkRecord, MarkRecord, TocItem } from "../../contract/types";
import { isValidMarkKey } from "../../shared/marks";
import { useTheme } from "../ThemeContext";

export type NavigationTab = "contents" | "bookmarks" | "marks";

const LOCAL_KEYS = ["a", "b", "c", "d", "e", "f"];
const GLOBAL_KEYS = ["A", "B", "C", "D"];

export function NavigationSheet({
  initialTab = "contents",
  format,
  page,
  pageCount,
  toc,
  bookmarks,
  localMarks,
  globalMarks,
  isCurrentBookmarked,
  onJumpToc,
  onJumpPage,
  onToggleBookmark,
  onJumpBookmark,
  onDeleteBookmark,
  onSetMark,
  onJumpMark,
  onDeleteMark,
  onClose,
}: {
  initialTab?: NavigationTab;
  format: BookFileFormat;
  page?: number;
  pageCount?: number;
  toc: readonly TocItem[];
  bookmarks: readonly BookmarkRecord[];
  localMarks: readonly MarkRecord[];
  globalMarks: readonly MarkRecord[];
  isCurrentBookmarked: boolean;
  onJumpToc: (item: TocItem) => void;
  onJumpPage: (pageNumber: number) => void;
  onToggleBookmark: () => void;
  onJumpBookmark: (bookmark: BookmarkRecord) => void;
  onDeleteBookmark: (id: string) => void;
  onSetMark: (key: string, label?: string) => void;
  onJumpMark: (mark: MarkRecord) => void;
  onDeleteMark: (mark: MarkRecord) => void;
  onClose: () => void;
}) {
  const { palette } = useTheme();
  const insets = useSafeAreaInsets();
  const [tab, setTab] = useState<NavigationTab>(initialTab);
  const [pageInput, setPageInput] = useState("");
  const [markKeyInput, setMarkKeyInput] = useState("a");
  const [markLabelInput, setMarkLabelInput] = useState("");

  function submitPage() {
    const parsed = Number.parseInt(pageInput.trim(), 10);
    if (!Number.isFinite(parsed) || parsed < 1) return;
    const bounded = pageCount ? Math.min(pageCount, parsed) : parsed;
    onJumpPage(bounded);
    setPageInput("");
    onClose();
  }

  function submitMark() {
    const k = markKeyInput.trim().slice(0, 1);
    if (!isValidMarkKey(k)) return;
    onSetMark(k, markLabelInput.trim() || undefined);
    setMarkLabelInput("");
  }

  return (
    <KeyboardAvoidingView
      style={styles.overlay}
      behavior={Platform.OS === "ios" ? "padding" : undefined}
      pointerEvents="box-none"
    >
      <View
        testID="nav-sheet"
        style={[
          styles.sheet,
          { backgroundColor: palette.paper, borderColor: palette.line, paddingBottom: Math.max(insets.bottom, 16) },
        ]}
      >
        <View style={styles.header}>
          <Text accessibilityRole="header" style={[styles.title, { color: palette.ink }]}>Go to</Text>
          <PaperAction testID="nav-close" label="Close navigation" iconOnly icon="close" onPress={onClose} />
        </View>
        <View style={[styles.tabs, { borderColor: palette.line }]} accessibilityRole="tablist">
          {(
            [
              { id: "contents", label: `Contents (${toc.length})` },
              { id: "bookmarks", label: `Bookmarks (${bookmarks.length})` },
              { id: "marks", label: `Marks (${localMarks.length + globalMarks.length})` },
            ] as const
          ).map((entry) => {
            const on = tab === entry.id;
            return (
              <Pressable
                key={entry.id}
                testID={`nav-tab-${entry.id}`}
                accessibilityRole="tab"
                accessibilityState={{ selected: on }}
                onPress={() => setTab(entry.id)}
                style={[styles.tab, { borderBottomColor: on ? palette.rust : "transparent" }]}
              >
                <Text style={[styles.tabLabel, { color: on ? palette.ink : palette.muted }]}>
                  {entry.label}
                </Text>
              </Pressable>
            );
          })}
        </View>

        {format === "pdf" ? (
          <View style={[styles.gotoRow, { borderBottomColor: palette.line }]}>
            <TextInput
              testID="nav-goto-page-input"
              accessibilityLabel="Go to page number"
              keyboardType="number-pad"
              returnKeyType="go"
              placeholder={pageCount ? `Go to page (1–${pageCount})` : "Go to page…"}
              placeholderTextColor={palette.muted}
              value={pageInput}
              onChangeText={setPageInput}
              onSubmitEditing={submitPage}
              style={[styles.gotoInput, { borderColor: palette.muted, color: palette.ink }]}
            />
            <PaperAction testID="nav-goto-page-submit" accessibilityLabel="Go to page" label="Go" icon="arrow" onPress={submitPage} />
          </View>
        ) : null}

        <ScrollView style={styles.list} contentContainerStyle={styles.listContent} keyboardShouldPersistTaps="handled">
          {tab === "contents" ? (
            toc.length === 0 ? (
              <View style={styles.emptyBox}>
                <Text style={[styles.emptyTitle, { color: palette.ink }]}>No table of contents</Text>
                <Text style={[styles.emptyBody, { color: palette.inkSecondary }]}>
                  {format === "pdf"
                    ? `This PDF has no outline.${pageCount ? ` Jump directly to any of its ${pageCount} pages above.` : ""}`
                    : "This document has no chapter headings."}
                </Text>
              </View>
            ) : (
              toc.map((item) => (
                <Pressable
                  key={item.id}
                  testID={`nav-toc-${item.id}`}
                  accessibilityRole="button"
                  onPress={() => {
                    onJumpToc(item);
                    onClose();
                  }}
                  style={[
                    styles.row,
                    { borderBottomColor: palette.line, paddingLeft: Math.min(3, Math.max(0, item.level - 1)) * layout.inset },
                  ]}
                >
                  <Text style={[styles.rowTitle, item.level > 1 && typeRamp.body, { color: palette.ink }]} numberOfLines={2}>
                    {item.label}
                  </Text>
                  {typeof item.page === "number" ? (
                    <Text style={[styles.pageNum, { color: palette.inkSecondary }]}>p. {item.page}</Text>
                  ) : null}
                </Pressable>
              ))
            )
          ) : null}

          {tab === "bookmarks" ? (
            <>
              <View style={[styles.actionStrip, { borderBottomColor: palette.line }]}>
                <PaperAction testID="nav-toggle-bookmark" icon="bookmark" onPress={onToggleBookmark}
                  label={isCurrentBookmarked ? "Remove bookmark here" : `Bookmark ${page ? `page ${page}` : "current spot"}`} />
              </View>
              {bookmarks.length === 0 ? (
                <View style={styles.emptyBox}>
                  <Text style={[styles.emptyTitle, { color: palette.ink }]}>No bookmarks yet</Text>
                  <Text style={[styles.emptyBody, { color: palette.inkSecondary }]}>
                    Bookmark a page or section to return to it quickly.
                  </Text>
                </View>
              ) : (
                bookmarks.map((bm) => (
                  <View key={bm.id} style={[styles.row, { borderBottomColor: palette.line }]}>
                    <Pressable
                      testID={`nav-bookmark-${bm.id}`}
                      accessibilityRole="button"
                      onPress={() => {
                        onJumpBookmark(bm);
                        onClose();
                      }}
                      style={styles.rowMain}
                    >
                      <Text style={[styles.rowTitle, { color: palette.ink }]}>{bm.label}</Text>
                      <Text style={[styles.caption, { color: palette.inkSecondary }]}>
                        {bm.page ? `Page ${bm.page}` : bm.section || "Saved spot"}
                      </Text>
                    </Pressable>
                    <PaperAction testID={`nav-bookmark-delete-${bm.id}`} label="Remove" color={palette.statusError}
                      accessibilityLabel={`Remove bookmark ${bm.label}`} onPress={() => onDeleteBookmark(bm.id)} />
                  </View>
                ))
              )}
            </>
          ) : null}

          {tab === "marks" ? (
            <>
              <View style={[styles.markCreator, { borderBottomColor: palette.line }]}>
                <Text style={[styles.sectionSub, { color: palette.inkSecondary }]}>
                  Set mark at current spot (a–z local · A–Z across books)
                </Text>
                <View style={styles.quickKeys}>
                  {[...LOCAL_KEYS, ...GLOBAL_KEYS].map((k) => {
                    const active = markKeyInput === k;
                    return (
                      <Pressable
                        key={k}
                        testID={`nav-mark-key-${k}`}
                        accessibilityRole="button"
                        accessibilityLabel={`Mark key ${k}`}
                        onPress={() => setMarkKeyInput(k)}
                        accessibilityState={{ selected: active }}
                        style={[styles.keyChip, { borderColor: active ? palette.rust : "transparent" }]}
                      >
                        <Text style={[styles.keyLabel, { color: active ? palette.rust : palette.ink }]}>{k}</Text>
                      </Pressable>
                    );
                  })}
                </View>
                <View style={styles.markFormRow}>
                  <TextInput
                    testID="nav-mark-label-input"
                    accessibilityLabel="Optional mark label"
                    placeholder="Optional note for this mark…"
                    placeholderTextColor={palette.muted}
                    value={markLabelInput}
                    onChangeText={setMarkLabelInput}
                    style={[styles.gotoInput, { borderColor: palette.muted, color: palette.ink }]}
                  />
                  <PaperAction testID="nav-mark-set" label={`Set ${markKeyInput}`}
                    accessibilityLabel={`Set mark ${markKeyInput}`} onPress={submitMark} />
                </View>
              </View>

              <View style={styles.groupHead}>
                <SectionLabel>This book <Text style={styles.localCase}>(a–z)</Text></SectionLabel>
              </View>
              {localMarks.length === 0 ? (
                <Text style={[styles.inlineEmpty, { color: palette.muted }]}>No book marks set yet.</Text>
              ) : (
                localMarks.map((mark) => (
                  <View key={`local-${mark.key}`} style={[styles.row, { borderBottomColor: palette.line }]}>
                    <Pressable
                      testID={`nav-mark-jump-${mark.key}`}
                      accessibilityRole="button"
                      onPress={() => {
                        onJumpMark(mark);
                        onClose();
                      }}
                      style={styles.rowMain}
                    >
                      <View style={styles.markRowHead}>
                        <Text style={[styles.markBadge, { color: palette.rust }]}>
                          {mark.key}
                        </Text>
                        <Text style={[styles.rowTitle, { color: palette.ink }]} numberOfLines={1}>
                          {mark.label || (mark.page ? `Page ${mark.page}` : mark.section || "Saved position")}
                        </Text>
                      </View>
                      <Text style={[styles.caption, { color: palette.inkSecondary }]}>
                        {mark.page ? `p. ${mark.page}` : mark.section || "Location saved"}
                      </Text>
                    </Pressable>
                    <PaperAction testID={`nav-mark-delete-${mark.key}`} label="Remove" color={palette.statusError}
                      accessibilityLabel={`Remove mark ${mark.key}`} onPress={() => onDeleteMark(mark)} />
                  </View>
                ))
              )}

              <View style={styles.groupHead}><SectionLabel>Global marks (A–Z)</SectionLabel></View>
              {globalMarks.length === 0 ? (
                <Text style={[styles.inlineEmpty, { color: palette.muted }]}>
                  No global marks yet. Pick A–D above to jump across books.
                </Text>
              ) : (
                globalMarks.map((mark) => (
                  <View key={`global-${mark.key}`} style={[styles.row, { borderBottomColor: palette.line }]}>
                    <Pressable
                      testID={`nav-mark-jump-${mark.key}`}
                      accessibilityRole="button"
                      onPress={() => {
                        onJumpMark(mark);
                        onClose();
                      }}
                      style={styles.rowMain}
                    >
                      <View style={styles.markRowHead}>
                        <Text style={[styles.markBadge, { color: palette.accent }]}>
                          {mark.key}
                        </Text>
                        <Text style={[styles.rowTitle, { color: palette.ink }]} numberOfLines={1}>
                          {mark.bookTitle || "Book"}
                        </Text>
                      </View>
                      <Text style={[styles.caption, { color: palette.inkSecondary }]} numberOfLines={1}>
                        {[mark.label, mark.page ? `p. ${mark.page}` : mark.section].filter(Boolean).join(" · ")}
                      </Text>
                    </Pressable>
                    <PaperAction testID={`nav-mark-delete-${mark.key}`} label="Remove" color={palette.statusError}
                      accessibilityLabel={`Remove global mark ${mark.key}`} onPress={() => onDeleteMark(mark)} />
                  </View>
                ))
              )}
            </>
          ) : null}
        </ScrollView>
      </View>
    </KeyboardAvoidingView>
  );
}

const styles = StyleSheet.create({
  overlay: { flex: 1 },
  sheet: { flex: 1, borderRightWidth: layout.hairline },
  header: {
    flexDirection: "row", alignItems: "center", justifyContent: "space-between",
    paddingLeft: layout.gutter, paddingRight: 8, minHeight: 56,
  },
  title: { ...typeRamp.heading, flexShrink: 1 },
  tabs: {
    flexDirection: "row", justifyContent: "space-between", alignItems: "stretch", flexWrap: "wrap",
    columnGap: 6, marginHorizontal: layout.inset, borderBottomWidth: layout.hairline,
  },
  tab: { minHeight: layout.target, justifyContent: "center", maxWidth: "100%", borderBottomWidth: 2 },
  tabLabel: typeRamp.label,
  gotoRow: {
    flexDirection: "row", gap: layout.gap, paddingHorizontal: layout.gutter, paddingVertical: layout.gap,
    borderBottomWidth: layout.hairline,
  },
  gotoInput: { ...typeRamp.body, flex: 1, minHeight: layout.target, borderBottomWidth: 1, paddingHorizontal: 0 },
  list: { flex: 1 },
  listContent: { paddingHorizontal: layout.gutter, paddingBottom: layout.inset },
  row: {
    flexDirection: "row", alignItems: "center", justifyContent: "space-between", gap: layout.gap,
    minHeight: 52, paddingVertical: 8, borderBottomWidth: layout.hairline,
  },
  rowMain: { flex: 1, gap: 2, minHeight: layout.target, justifyContent: "center" },
  rowTitle: { ...typeRamp.passage, flexShrink: 1 },
  pageNum: { ...typeRamp.folio, fontVariant: ["tabular-nums"] },
  caption: { ...typeRamp.meta },
  actionStrip: { paddingVertical: 6, alignItems: "flex-start", borderBottomWidth: layout.hairline },
  emptyBox: { paddingVertical: layout.gutter, gap: 6 },
  emptyTitle: typeRamp.title,
  emptyBody: typeRamp.body,
  markCreator: { paddingVertical: layout.inset, gap: 8, borderBottomWidth: layout.hairline },
  sectionSub: typeRamp.body,
  quickKeys: { flexDirection: "row", flexWrap: "wrap", gap: 4 },
  keyChip: {
    minWidth: layout.target, minHeight: layout.target, borderBottomWidth: 2,
    alignItems: "center", justifyContent: "center",
  },
  keyLabel: typeRamp.title,
  markFormRow: { flexDirection: "row", gap: layout.gap },
  groupHead: { paddingTop: layout.gutter, paddingBottom: 4 },
  localCase: { textTransform: "lowercase" },
  inlineEmpty: { ...typeRamp.body, paddingVertical: 8 },
  markRowHead: { flexDirection: "row", alignItems: "center", gap: 8 },
  markBadge: { ...typeRamp.title, minWidth: 22, textAlign: "center" },
});
