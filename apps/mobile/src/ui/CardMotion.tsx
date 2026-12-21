import { memo, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { Animated, Easing, StyleSheet, useWindowDimensions, type StyleProp, type ViewStyle } from "react-native";
import { useTheme } from "./ThemeContext";

interface MotionProps {
  open: boolean;
  children: ReactNode;
  style?: StyleProp<ViewStyle>;
  onClosed?: () => void;
}

// Preserve the last real card until exit finishes, even if the caller clears its selection.
const MotionBody = memo(
  function MotionBody({ children }: Pick<MotionProps, "open" | "children">) { return <>{children}</>; },
  (_previous, next) => !next.open,
);

export function useReducedMotion() {
  return useTheme().reducedMotion;
}

const durations = {
  unfold: { enter: 310, exit: 210 },
  slide: { enter: 250, exit: 210 },
};

function useReveal(kind: keyof typeof durations, open: boolean, onClosed?: () => void, animateOnMount = true) {
  // Restored disclosures have their natural height on the first layout pass.
  const [restored, setRestored] = useState(open && !animateOnMount);
  if (!open && restored) setRestored(false);
  const reduced = useReducedMotion() || restored;
  const [progress] = useState(() => new Animated.Value(reduced && open ? 1 : 0));
  const [present, setPresent] = useState(open);
  if (open && !present) setPresent(true);
  const closed = useRef(onClosed);
  useLayoutEffect(() => { closed.current = onClosed; }, [onClosed]);

  useLayoutEffect(() => {
    if (!present) return;
    const finish = () => {
      if (!open) {
        setPresent(false);
        closed.current?.();
      }
    };
    if (reduced) {
      progress.setValue(open ? 1 : 0);
      finish();
      return;
    }
    const animation = Animated.timing(progress, {
      toValue: open ? 1 : 0,
      duration: open ? durations[kind].enter : durations[kind].exit,
      easing: open ? Easing.bezier(0.22, 0.75, 0.2, 1) : Easing.bezier(0.36, 0, 0.5, 1),
      useNativeDriver: kind === "slide",
      isInteraction: false,
    });
    let current = true;
    animation.start(({ finished }) => { if (finished && current) finish(); });
    return () => {
      current = false;
      animation.stop();
    };
  }, [kind, open, present, progress, reduced]);

  return { mounted: open || present, progress, reduced };
}

/** Measure the uncompressed card inside a clip so text never shrinks as the next line moves. */
export function Unfold({ open, children, style, contentStyle, onClosed, animateOnMount, origin = "top" }: MotionProps & {
  contentStyle?: StyleProp<ViewStyle>;
  animateOnMount?: boolean;
  origin?: "top" | "bottom";
}) {
  const { mounted, progress, reduced } = useReveal("unfold", open, onClosed, animateOnMount);
  const [height, setHeight] = useState(0);
  if (!mounted) return null;
  const bottom = origin === "bottom";
  return (
    <Animated.View
      pointerEvents={open ? "auto" : "none"}
      accessibilityElementsHidden={!open}
      importantForAccessibility={open ? "auto" : "no-hide-descendants"}
      style={[style, !reduced && {
        height: Animated.multiply(progress, height),
        overflow: "hidden",
        opacity: progress.interpolate({ inputRange: [0, 0.6, 1], outputRange: [0, 1, 1] }),
      }]}
    >
      <Animated.View
        style={[!reduced && styles.body, !reduced && {
          ...(bottom ? { bottom: 0 } : { top: 0 }),
          transform: [{ translateY: progress.interpolate({ inputRange: [0, 1], outputRange: [bottom ? 8 : -8, 0] }) }],
        }, contentStyle]}
        onLayout={(event) => setHeight(Math.ceil(event.nativeEvent.layout.height))}
      >
        <MotionBody open={open}>{children}</MotionBody>
      </Animated.View>
    </Animated.View>
  );
}

/** Slide the panel as a unit without resizing or rewrapping its contents. */
export function Slide({ open, edge = "right", children, style, onClosed }: MotionProps & { edge?: "left" | "right" }) {
  const { mounted, progress, reduced } = useReveal("slide", open, onClosed);
  const { width } = useWindowDimensions();
  const [panelWidth, setPanelWidth] = useState(0);
  if (!mounted) return null;
  const distance = (edge === "left" ? -1 : 1) * (panelWidth || width);
  return (
    <Animated.View
      onLayout={(event) => setPanelWidth(event.nativeEvent.layout.width)}
      pointerEvents={open ? "auto" : "none"}
      accessibilityElementsHidden={!open}
      importantForAccessibility={open ? "auto" : "no-hide-descendants"}
      style={[style, !reduced && { transform: [
        { translateX: progress.interpolate({ inputRange: [0, 1], outputRange: [distance, 0] }) },
      ] }]}
    >
      <MotionBody open={open}>{children}</MotionBody>
    </Animated.View>
  );
}

const styles = StyleSheet.create({
  body: { position: "absolute", left: 0, right: 0 },
});
