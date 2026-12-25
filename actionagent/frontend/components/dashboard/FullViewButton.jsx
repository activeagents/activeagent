import React, { useEffect, useState } from 'react';
import { Icon } from './WorkspaceIcon';

// Embedded dashboards may lack fullscreen permission. Keep the same control
// and keyboard exit for a viewport-sized view in that case.
// `onToggle` is told when the view expands and when it is restored.
export default function FullViewButton({ onToggle }) {
  const [target, setTarget] = useState(null);
  useEffect(() => {
    if (!target) return undefined;
    const { panel, button } = target;
    const outside = [];
    for (let node = panel; node.parentElement && node !== document.body; node = node.parentElement) {
      for (const sibling of node.parentElement.children) {
        if (sibling !== node && !sibling.inert) {
          sibling.inert = true;
          outside.push(sibling);
        }
      }
    }
    panel.setAttribute('data-expanded', '');
    onToggle?.(true);
    const onChange = () => {
      if (!document.fullscreenElement) setTarget(null);
    };
    const onEscape = event => {
      if (event.key !== 'Escape' || panel.querySelector('dialog[open]') || event.target.matches('canvas')) return;
      event.preventDefault();
      setTarget(null);
    };
    document.addEventListener('fullscreenchange', onChange);
    document.addEventListener('keydown', onEscape, true);
    return () => {
      document.removeEventListener('fullscreenchange', onChange);
      document.removeEventListener('keydown', onEscape, true);
      if (document.fullscreenElement === panel) document.exitFullscreen().catch(() => {});
      panel.removeAttribute('data-expanded');
      outside.forEach(node => { node.inert = false; });
      button.focus({ preventScroll: true });
      onToggle?.(false);
    };
  }, [target, onToggle]);

  const toggle = event => {
    if (target) return setTarget(null);
    const button = event.currentTarget;
    const panel = button.closest('[data-full-view]');
    setTarget({ panel, button });
    if (document.fullscreenEnabled) panel.requestFullscreen().catch(() => {});
  };
  const label = target ? 'Exit full screen' : 'Full screen';
  return <button type="button" title={label} aria-label={label} className="aa-expand" onClick={toggle}>
    <Icon name={target ? 'Restore' : 'Expand'} />
  </button>;
}
