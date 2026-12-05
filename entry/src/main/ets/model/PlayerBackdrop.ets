// Pure data and transition bookkeeping for the player backdrop. Kept free of
// ArkUI imports so the switching rules can be unit tested on Node.

export class BackdropShades {
  top: string = '#000000';
  middle: string = '#000000';
  bottom: string = '#000000';

  constructor(top: string = '#000000', middle: string = '#000000', bottom: string = '#000000') {
    this.top = top;
    this.middle = middle;
    this.bottom = bottom;
  }

  signature(): string {
    return this.top + '|' + this.middle + '|' + this.bottom;
  }

  copy(): BackdropShades {
    return new BackdropShades(this.top, this.middle, this.bottom);
  }
}

export interface FadePlan {
  animate: boolean;
  continuing: boolean;
  version: number;
}

// A single cross-fade is always in flight at most. Starting a new target bumps
// the version, so the previous animation's onFinish is ignored and can never
// commit an older colour over the newest one.
export class BackdropTransition {
  private version: number = 0;

  begin(next: BackdropShades, currentIncoming: BackdropShades,
    currentFront: BackdropShades, opacity: number): FadePlan {
    const signature = next.signature();
    if (opacity >= 0.999 && signature === currentIncoming.signature()) {
      return { animate: false, continuing: false, version: this.version };
    }
    if (opacity <= 0.001 && signature === currentFront.signature()) {
      return { animate: false, continuing: false, version: this.version };
    }
    this.version++;
    return { animate: true, continuing: opacity > 0.001, version: this.version };
  }

  // Returns true only for the newest animation. A stale onFinish must not clear
  // the incoming layer or replace the front colour.
  finish(version: number): boolean {
    return version === this.version;
  }

  currentVersion(): number {
    return this.version;
  }
}
