// Existing page IDs: 0 = listening, 1 = library, 2 = account.
// The official tab bar is arranged library / listening / account.
export function pageToTabIndex(page: number): number {
  return page === 1 ? 0 : page === 2 ? 2 : 1;
}

export function tabIndexToPage(index: number): number {
  return index === 0 ? 1 : index === 2 ? 2 : 0;
}


// Keep click intent in the page, not in the custom TabBar builder: HdsTabs can
// rebuild that builder after changing selection but before delivering onClick.
export class PlaybackTabIntent {
  private pressedOnPlayer: boolean | undefined = undefined;
  private enteringPlayer: boolean = false;

  beginGesture(page: number): void {
    this.pressedOnPlayer = page === 0;
    this.enteringPlayer = false;
  }

  cancelGesture(): void {
    this.pressedOnPlayer = false;
    this.enteringPlayer = false;
  }

  beforePageChange(currentPage: number, nextPage: number): void {
    if (currentPage !== 0 && nextPage === 0) { this.enteringPlayer = true; }
  }

  shouldToggle(page: number): boolean {
    const wasOnPlayer = this.pressedOnPlayer ?? (page === 0);
    const toggle = wasOnPlayer && page === 0 && !this.enteringPlayer;
    this.pressedOnPlayer = undefined;
    this.enteringPlayer = false;
    return toggle;
  }
}
