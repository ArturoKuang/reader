import { useRef, type ComponentRef } from "react";
import { ScrollView, type NativeScrollEvent, type NativeSyntheticEvent } from "react-native";

/** Remember a list's reading position only for the lifetime of a passage jump. */
export function useListPosition(ready: boolean, initialY = 0) {
  const ref = useRef<ComponentRef<typeof ScrollView>>(null);
  const offset = useRef(initialY);
  const waiting = useRef(initialY > 0);
  return {
    current: () => offset.current,
    top: () => ref.current?.scrollTo({ y: 0, animated: false }),
    scrollProps: {
      ref,
      scrollEventThrottle: 32,
      onScroll: (event: NativeSyntheticEvent<NativeScrollEvent>) => {
        offset.current = Math.max(0, event.nativeEvent.contentOffset.y);
      },
      onContentSizeChange: () => {
        // Native scrolling clamps to the new size if another device removed rows.
        if (!ready || !waiting.current) return;
        waiting.current = false;
        ref.current?.scrollTo({ y: initialY, animated: false });
      },
    },
  };
}
