import { Icon } from "../Icon";
import type { BookFileFormat } from "../../contract/bookIdentity";
import { useState } from "react";
import { KeyboardAvoidingView, Platform, Pressable, ScrollView, StyleSheet, Text, TextInput, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { BookmarkRecord, MarkRecord, TocItem } from "../../contract/types";
import { isValidMarkKey } from "../../shared/marks";
import { useTheme } from "../ThemeProvider";
import { tokens } from "../tokens";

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
          <Text style={[styles.title, { color: palette.ink }]}>Go to</Text>
          <Pressable testID="nav-close" accessibilityRole="button" accessibilityLabel="Close navigation"
            style={styles.close} onPress={onClose}>
            <Icon name="close" color={palette.ink} size={18} />
          </Pressable>
        </View>
        <View style={styles.tabs} accessibilityRole="tablist">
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
                style={[styles.tab, on && { backgroundColor: palette.subtle }]}
              >
                <Text style={[styles.tabLabel, { color: on ? palette.ink : palette.inkSecondary }, on && styles.bold]}>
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
              style={[styles.gotoInput, { backgroundColor: palette.subtle, color: palette.ink }]}
            />
            <Pressable
              testID="nav-goto-page-submit"
              accessibilityRole="button"
              accessibilityLabel="Go to page"
              onPress={submitPage}
              style={[styles.goButton, { backgroundColor: palette.accent }]}
            >
              <Text style={[styles.goLabel, { color: palette.accentInk }]}>Go</Text>
            </Pressable>
          </View>
        ) : null}

        <ScrollView style={styles.list} keyboardShouldPersistTaps="handled">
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
                    { borderBottomColor: palette.line, paddingLeft: 14 + Math.min(3, Math.max(0, item.level - 1)) * 16 },
                  ]}
                >
                  <Text style={[styles.rowTitle, { color: palette.ink }]} numberOfLines={2}>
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
                <Pressable
                  testID="nav-toggle-bookmark"
                  accessibilityRole="button"
                  onPress={onToggleBookmark}
                  style={[styles.primaryBtn, { backgroundColor: palette.accent }]}
                >
                  <Text style={[styles.primaryBtnLabel, { color: palette.accentInk }]}>
                    {isCurrentBookmarked ? "Remove bookmark here" : `Bookmark ${page ? `page ${page}` : "current spot"}`}
                  </Text>
                </Pressable>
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
                    <Pressable
                      testID={`nav-bookmark-delete-${bm.id}`}
                      accessibilityRole="button"
                      accessibilityLabel={`Remove bookmark ${bm.label}`}
                      onPress={() => onDeleteBookmark(bm.id)}
                      style={styles.deleteBtn}
                    >
                      <Text style={[styles.deleteLabel, { color: palette.statusError }]}>Remove</Text>
                    </Pressable>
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
                        style={[
                          styles.keyChip,
                          {
                            backgroundColor: active ? palette.ink : palette.subtle,
                            borderColor: active ? palette.ink : palette.line,
                          },
                        ]}
                      >
                        <Text style={[styles.keyLabel, { color: active ? palette.paper : palette.ink }]}>{k}</Text>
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
                    style={[styles.gotoInput, { backgroundColor: palette.subtle, color: palette.ink }]}
                  />
                  <Pressable
                    testID="nav-mark-set"
                    accessibilityRole="button"
                    accessibilityLabel={`Set mark ${markKeyInput}`}
                    onPress={submitMark}
                    style={[styles.goButton, { backgroundColor: palette.accent }]}
                  >
                    <Text style={[styles.goLabel, { color: palette.accentInk }]}>Set {markKeyInput}</Text>
                  </Pressable>
                </View>
              </View>

              <Text style={[styles.groupHead, { color: palette.inkSecondary }]}>This book (a–z)</Text>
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
                        <Text style={[styles.markBadge, { backgroundColor: palette.subtle, color: palette.ink }]}>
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
                    <Pressable
                      testID={`nav-mark-delete-${mark.key}`}
                      accessibilityRole="button"
                      accessibilityLabel={`Remove mark ${mark.key}`}
                      onPress={() => onDeleteMark(mark)}
                      style={styles.deleteBtn}
                    >
                      <Text style={[styles.deleteLabel, { color: palette.statusError }]}>Remove</Text>
                    </Pressable>
                  </View>
                ))
              )}

              <Text style={[styles.groupHead, { color: palette.inkSecondary }]}>Global marks (A–Z)</Text>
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
                        <Text style={[styles.markBadge, { backgroundColor: palette.accent, color: palette.accentInk }]}>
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
                    <Pressable
                      testID={`nav-mark-delete-${mark.key}`}
                      accessibilityRole="button"
                      accessibilityLabel={`Remove global mark ${mark.key}`}
                      onPress={() => onDeleteMark(mark)}
                      style={styles.deleteBtn}
                    >
                      <Text style={[styles.deleteLabel, { color: palette.statusError }]}>Remove</Text>
                    </Pressable>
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
  sheet: { flex: 1, paddingTop: 6, borderRightWidth: 1 },
  header: { flexDirection: "row", alignItems: "center", justifyContent: "space-between", paddingHorizontal: 15 },
  title: { fontSize: tokens.type.heading.size, fontWeight: tokens.type.heading.weight },
  close: { minHeight: tokens.touchTarget, minWidth: tokens.touchTarget, justifyContent: "center", alignItems: "center" },
  tabs: { flexDirection: "row", gap: 6, paddingHorizontal: 14, paddingBottom: 10 },
  tab: { flex: 1, minHeight: tokens.touchTarget, borderRadius: 10, alignItems: "center", justifyContent: "center", paddingHorizontal: 4 },
  tabLabel: { fontSize: 13 },
  bold: { fontWeight: "600" },
  gotoRow: { flexDirection: "row", gap: 8, paddingHorizontal: 14, paddingBottom: 10, borderBottomWidth: 1 },
  gotoInput: { flex: 1, minHeight: tokens.touchTarget, borderRadius: 10, paddingHorizontal: 12, fontSize: 16 },
  goButton: { minHeight: tokens.touchTarget, minWidth: 64, borderRadius: 10, alignItems: "center", justifyContent: "center", paddingHorizontal: 14 },
  goLabel: { fontSize: 15, fontWeight: "600" },
  list: { flex: 1 },
  row: {
    flexDirection: "row",
    alignItems: "center",
    justifyContent: "space-between",
    gap: 10,
    minHeight: 50,
    paddingHorizontal: 14,
    paddingVertical: 10,
    borderBottomWidth: 1,
  },
  rowMain: { flex: 1, gap: 2 },
  rowTitle: { fontSize: 15, fontWeight: "500", flexShrink: 1 },
  pageNum: { fontSize: 13, fontVariant: ["tabular-nums"] },
  caption: { fontSize: 13 },
  actionStrip: { paddingHorizontal: 14, paddingVertical: 10, borderBottomWidth: 1 },
  primaryBtn: { minHeight: tokens.touchTarget, borderRadius: 10, alignItems: "center", justifyContent: "center", paddingHorizontal: 16 },
  primaryBtnLabel: { fontSize: 15, fontWeight: "600" },
  deleteBtn: { minHeight: tokens.touchTarget, justifyContent: "center", paddingHorizontal: 8 },
  deleteLabel: { fontSize: 13, fontWeight: "600" },
  emptyBox: { padding: 24, gap: 6 },
  emptyTitle: { fontSize: 16, fontWeight: "600" },
  emptyBody: { fontSize: 14, lineHeight: 20 },
  markCreator: { paddingHorizontal: 14, paddingVertical: 10, gap: 10, borderBottomWidth: 1 },
  sectionSub: { fontSize: 12, fontWeight: "600" },
  quickKeys: { flexDirection: "row", flexWrap: "wrap", gap: 6 },
  keyChip: {
    minWidth: 36,
    minHeight: 36,
    borderRadius: 8,
    borderWidth: 1,
    alignItems: "center",
    justifyContent: "center",
  },
  keyLabel: { fontSize: 14, fontWeight: "600", fontVariant: ["tabular-nums"] },
  markFormRow: { flexDirection: "row", gap: 8 },
  groupHead: { fontSize: 12, fontWeight: "600", textTransform: "uppercase", letterSpacing: 0.4, paddingHorizontal: 14, paddingTop: 12, paddingBottom: 4 },
  inlineEmpty: { fontSize: 13, paddingHorizontal: 14, paddingVertical: 8 },
  markRowHead: { flexDirection: "row", alignItems: "center", gap: 8 },
  markBadge: {
    width: 24,
    height: 24,
    borderRadius: 6,
    textAlign: "center",
    textAlignVertical: "center",
    fontSize: 13,
    fontWeight: "700",
    overflow: "hidden",
    lineHeight: 24,
  },
});
