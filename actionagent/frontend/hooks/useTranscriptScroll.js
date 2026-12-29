import { useLayoutEffect, useRef } from 'react';

// Follow new rows while pinned. A reader who scrolled up stays in place,
// even when the transcript is temporarily hidden on a narrow screen.
export default function useTranscriptScroll({ count, visible = true, height, threshold = 48 }) {
  const ref = useRef(null);
  const pinned = useRef(true);
  useLayoutEffect(() => {
    const node = ref.current;
    if (visible && node && pinned.current) node.scrollTop = node.scrollHeight;
  }, [count, visible, height]);
  const onScroll = ({ currentTarget: node }) => {
    if (visible) pinned.current = node.scrollHeight - node.scrollTop - node.clientHeight < threshold;
  };
  return { ref, onScroll };
}
