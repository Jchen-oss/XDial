// HomeLayout.swift breakpoints. Keep the dial independent of the scene and
// account sections. Extra content belongs in the page's vertical scroll view.
export function splitHome(width: number, height: number): boolean {
  return width >= 900 || (width >= 700 && width >= height * 0.9);
}

export function spaciousHome(width: number, height: number): boolean {
  return width >= 700 && height >= 700;
}

export function homeInset(width: number, height: number): number {
  if (spaciousHome(width, height)) return 36;
  return splitHome(width, height) ? 32 : 20;
}

export function dialSize(width: number, height: number): number {
  const wide = splitHome(width, height);
  if (spaciousHome(width, height)) {
    return wide ? Math.min(268, Math.max(210, height * 0.31)) :
      Math.min(256, Math.max(204, height * 0.23));
  }
  if (wide) return Math.min(240, Math.max(170, height * 0.36));
  return Math.min(216, Math.max(160, height * 0.26));
}
