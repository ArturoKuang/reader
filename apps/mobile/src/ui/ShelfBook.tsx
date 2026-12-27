import { ActivityIndicator, Pressable, StyleSheet, Text, View } from "react-native";
import { librarySubtitle, shelfCaption, type LibraryBook } from "../library/catalog";
import { BookCover } from "./BookCover";
import { typeRamp } from "./Paper";
import { useTheme } from "./ThemeContext";

/** One book on a shelf of covers. */
export function ShelfBook({ book, width, busy, testID, onPress }: {
  book: LibraryBook; width: number; busy?: boolean; testID: string; onPress: () => void;
}) {
  const { palette } = useTheme();
  const trouble = book.upload === "failed" || book.upload === "paused" || book.waitingForSpace;
  return (
    <Pressable testID={testID} accessibilityRole="button" accessibilityLabel={`${book.title}, ${librarySubtitle(book)}`} onPress={onPress}
      style={({ pressed }) => [{ width }, pressed && styles.pressed]}>
      <View style={styles.cover}>
        <BookCover book={book} width={width} />
        {busy || book.upload === "uploading" ? <View style={styles.busy}><ActivityIndicator color="#FFFFFF" /></View> : null}
      </View>
      <Text numberOfLines={2} ellipsizeMode="tail" style={[styles.title, { color: palette.ink }]}>{book.title}</Text>
      <Text numberOfLines={2} style={[styles.caption, { color: trouble ? palette.statusError : palette.muted }]}>{shelfCaption(book)}</Text>
    </Pressable>
  );
}

const styles = StyleSheet.create({
  pressed: { opacity: 0.7, transform: [{ scale: 0.98 }] },
  cover: { marginBottom: 9 },
  busy: { ...StyleSheet.absoluteFill, borderRadius: 4, alignItems: "center", justifyContent: "center", backgroundColor: "rgba(0,0,0,0.35)" },
  title: { fontSize: 13, lineHeight: 17, fontWeight: "600" },
  caption: { ...typeRamp.meta, fontVariant: ["tabular-nums"], marginTop: 1 },
});
