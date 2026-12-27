import { memo } from "react";
import { ActivityIndicator, Image, StyleSheet, Text, View } from "react-native";
import type { LibraryBook } from "../library/catalog";
import { useTheme } from "./ThemeContext";
import { mono, serif, serifStrong } from "./typography";

const cloth = ["#294561", "#27574F", "#864538", "#60485F", "#41553C", "#75512F"];
const foil = "#F0D49D";
const stock = "#FFF2CB";

/** A book as it looks on the shelf: its own cover once it has been opened here, or its title until then. */
export const BookCover = memo(function BookCover({ book, width, busy }: { book: LibraryBook; width: number; busy?: boolean }) {
  const { isDark } = useTheme();
  const article = book.format === "markdown" || book.format === "html";
  const binding = cloth[(Number.parseInt(book.sha256.slice(0, 4), 16) || 0) % cloth.length];
  const type = (size: number) => ({ fontSize: width * size, lineHeight: width * size * 1.22 });
  return (
    <View
      style={[styles.book, { width, height: width * 1.5, backgroundColor: article || book.cover ? "#FFFFFF" : binding }]}
      accessible={false} accessibilityElementsHidden importantForAccessibility="no-hide-descendants"
    >
      <View style={styles.face}>
        {book.cover ? <Image source={{ uri: book.cover }} resizeMode="cover" style={StyleSheet.absoluteFill} /> : article ? (
          <View style={{ padding: width * 0.09, gap: width * 0.055 }}>
            <Text allowFontScaling={false} numberOfLines={5} style={[styles.typed, type(0.096)]}>{book.format === "markdown" ? "# " : ""}{book.title}</Text>
            {[0.94, 0.86, 0.97, 0.62, 0, 0.9, 0.95, 0.8, 0.4].map((part, index) => (
              <View key={index} style={[styles.line, { width: `${part * 100}%`, height: width * 0.018 }]} />
            ))}
          </View>
        ) : (
          <View style={[styles.frame, { margin: width * 0.07, padding: width * 0.06 }]}>
            <Text allowFontScaling={false} numberOfLines={6} style={[styles.title, type(0.115)]}>{book.title}</Text>
          </View>
        )}
        {!article && !book.cover ? <><View style={styles.spine} /><View style={styles.hinge} /></> : null}
        {isDark ? <View style={styles.dim} /> : null}
        {busy ? <View style={styles.busy}><ActivityIndicator color="#FFFFFF" /></View> : null}
      </View>
    </View>
  );
});

const styles = StyleSheet.create({
  book: {
    borderRadius: 4, elevation: 3,
    shadowColor: "#000000", shadowOffset: { width: 0, height: 4 }, shadowRadius: 8, shadowOpacity: 0.22,
  },
  face: { flex: 1, borderRadius: 4, overflow: "hidden", borderWidth: StyleSheet.hairlineWidth, borderColor: "rgba(0,0,0,0.16)" },
  typed: { fontFamily: mono, fontWeight: "600", color: "#23221F" },
  line: { borderRadius: 2, backgroundColor: "#D9D7D1" },
  frame: { flex: 1, borderWidth: StyleSheet.hairlineWidth, borderColor: `${foil}99` },
  title: { fontFamily: serif, fontWeight: serifStrong, color: stock },
  spine: { position: "absolute", left: 0, top: 0, bottom: 0, width: "2.5%", backgroundColor: "rgba(0,0,0,0.16)" },
  hinge: { position: "absolute", left: "2.5%", top: 0, bottom: 0, width: "2%", backgroundColor: "rgba(255,255,255,0.14)" },
  busy: { ...StyleSheet.absoluteFill, alignItems: "center", justifyContent: "center", backgroundColor: "rgba(0,0,0,0.35)" },
  // White paper glares on a dark page.
  dim: { ...StyleSheet.absoluteFill, backgroundColor: "rgba(0,0,0,0.12)" },
});
