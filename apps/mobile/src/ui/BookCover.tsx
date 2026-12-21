import { memo } from "react";
import { StyleSheet, View } from "react-native";
import Svg, { Circle, G, Path } from "react-native-svg";
import type { LibraryBook } from "../library/catalog";

// A tiny cloth binding, drawn locally for books without jacket imagery. Its
// design follows the file across renames and moves. Both Moby-Dick editions
// share the sea motif, each with its own illustration.
const cloth = ["#294561", "#27574F", "#864538", "#60485F", "#41553C", "#75512F"];
const foil = "#F0D49D";
const stock = "#FFF2CB";

function Sea({ ship }: { ship: boolean }) {
  return (
    <G stroke={foil} strokeWidth={0.95} fill="none" strokeLinecap="round">
      <Circle cx={ship ? 25 : 53} cy={30} r={7} fill={foil} />
      {ship ? (
        <>
          <Path d="M20 63Q38 66 65 61L57 69H28ZM45 24V63M31 40V63M55 38V62M41 27H51L45 30" />
          <Path fill={stock} d="M42 32Q29 42 33 57Q37 53 42 56ZM48 32Q56 49 61 54Q55 52 48 56ZM28 43L17 60L28 58Z" />
          <Path d="M16 36l5 1m-4 2h9m29-13q2-2 4 1q2-3 4-2" />
        </>
      ) : (
        <>
          <Path fill={stock} d="M42 45Q31 35 17 41C24 42 22 54 35 54Q41 55 37 67L47 67Q43 55 50 54C61 52 60 43 67 39Q55 35 42 45Z" />
          <Path stroke="#294561" d="M22 42Q34 42 40 53M26 46L35 51M61 41Q50 43 45 53M57 45L49 50M41 49L42 62" />
          <Path d="M21 56Q29 57 30 62M22 60L25 62M56 58L52 62M57 62L63 59M15 29Q18 27 21 31Q23 27 26 27" />
        </>
      )}
      <Path d="M13 67q6-4 12 0t12 0t12 0t12 0t8 0M13 72q5 3 12 0t12 0t12 0t12 0t8 0M16 77q5-3 10 0t12 0t12 0t12 0M25 82q5-3 11 0t12 0t9 0M37 87h11" />
    </G>
  );
}

function Mountains() {
  return (
    <G fill="none" stroke={foil} strokeWidth={1} strokeLinejoin="round">
      <Circle cx={50} cy={42} r={11} fill={foil} />
      <Path d="M13 63L34 33L49 59L57 48L69 65M13 68L34 49L45 65L56 58L69 72M14 72L29 61L45 72L58 67L69 75" />
      <Path d="M25 46L34 33L43 49L35 44L33 50L30 44Z" fill={stock} />
      <Path d="M16 77H66M26 81H55M36 85H47M15 34H26M18 31H30" />
    </G>
  );
}

function Orrery() {
  return (
    <G fill="none" stroke={foil} strokeWidth={0.9}>
      <Circle cx={41} cy={54} r={24} />
      <Circle cx={41} cy={54} r={17} />
      <Circle cx={41} cy={54} r={8} fill={stock} />
      <Path d="M12 63Q55 20 68 37T12 63M21 29Q54 38 58 75T21 29M41 82V89M36 89H46" />
      <Circle cx={62} cy={42} r={3} fill={foil} />
      <Circle cx={28} cy={66} r={2} fill={foil} />
    </G>
  );
}

export const BookCover = memo(function BookCover({ book }: { book: LibraryBook }) {
  const bundled = book.source === "sample" || book.source === "both";
  const seed = Number.parseInt(book.sha256.slice(0, 4), 16) || 0;
  const index = bundled ? (book.format === "markdown" ? 2 : book.format === "epub" ? 1 : 0) : seed % cloth.length;
  const plate = bundled ? (book.format === "markdown" ? 3 : index) : Math.floor(seed / cloth.length) % 4;
  return (
    <View
      style={[styles.binding, { backgroundColor: cloth[index] }]}
      accessible={false} accessibilityElementsHidden importantForAccessibility="no-hide-descendants"
    >
      <Svg width="100%" height="100%" viewBox="0 0 76 106">
        <Path d="M1 1V105M5 0V106" stroke="#05070A" strokeWidth={2} opacity={0.32} />
        <Path d="M3 1V105M7 1V105M10 1H73" stroke={stock} opacity={0.21} />
        <Path d="M11 6H70V100H11ZM13 11H68M13 95H68" stroke={foil} fill="none" opacity={0.78} strokeWidth={0.75} />
        <Path d="M41 14L42.5 18L46 19L42.5 20L41 24L39.5 20L36 19L39.5 18ZM21 18h2v2h-2ZM59 18h2v2h-2Z" fill={stock} />
        {plate <= 1 ? <Sea ship={plate === 1} /> : plate === 2 ? <Mountains /> : <Orrery />}
      </Svg>
    </View>
  );
});

const styles = StyleSheet.create({
  binding: {
    width: 76, height: 106, borderRadius: 3,
    shadowColor: "#261F15", shadowOffset: { width: 1, height: 2 }, shadowRadius: 2, shadowOpacity: 0.18,
  },
});
