// dvh does not follow the keyboard in browsers that resize only the visual
// viewport. Keep the chat shell inside that viewport, including browser panning.
export function chatViewport(node, enabled) {
  const viewport = window.visualViewport;
  const update = () => {
    if (!enabled) return;
    // Fit the visible rectangle while a phone layout still fits. Below
    // 320 CSS px, keep native pinch/pan rather than squeezing the controls.
    // On larger layouts don't force a mobile reflow on desktop pinch.
    const scale = viewport?.scale || 1;
    const phone = viewport && window.innerWidth < 768 && viewport.width >= 320;
    const fit = scale === 1 || phone;
    const top = fit ? (viewport?.offsetTop ?? 0) : 0;
    const visibleHeight = viewport ? viewport.height * (fit ? 1 : scale) : window.innerHeight;
    // iOS shrinks innerHeight with the keyboard but keeps the layout height, which
    // offsetTop is measured in. Using innerHeight alone subtracts the keyboard twice.
    const layoutHeight = Math.max(window.innerHeight, document.documentElement.clientHeight);
    const height = Math.min(visibleHeight, layoutHeight - top);
    if (phone) {
      node.style.setProperty('--chat-viewport-width', `${viewport.width}px`);
      node.style.setProperty('--chat-viewport-left', `${viewport.offsetLeft}px`);
    } else {
      node.style.removeProperty('--chat-viewport-width');
      node.style.removeProperty('--chat-viewport-left');
    }
    node.style.setProperty('--chat-viewport-height', `${height}px`);
    node.style.setProperty('--chat-viewport-top', `${top}px`);
  };
  const clear = () => {
    node.style.removeProperty('--chat-viewport-width');
    node.style.removeProperty('--chat-viewport-left');
    node.style.removeProperty('--chat-viewport-height');
    node.style.removeProperty('--chat-viewport-top');
  };
  viewport?.addEventListener('resize', update);
  viewport?.addEventListener('scroll', update);
  window.addEventListener('resize', update);
  update();
  return {
    update(value) {
      enabled = value;
      if (enabled) update();
      else clear();
    },
    destroy() {
      viewport?.removeEventListener('resize', update);
      viewport?.removeEventListener('scroll', update);
      window.removeEventListener('resize', update);
      clear();
    },
  };
}
