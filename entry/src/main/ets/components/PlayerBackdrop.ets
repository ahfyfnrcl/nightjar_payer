import { BackdropShades, BackdropTransition, FadePlan } from '../model/PlayerBackdrop';

// Two flat gradient layers cross-faded in place. The component never rebuilds
// the pager or the cover; it only fades a new opaque gradient over the previous
// one. No blur and no continuous animation.
@Component
export struct PlayerBackdrop {
  @Prop @Watch('onShadesChanged') shades: BackdropShades = new BackdropShades();
  @State private front: BackdropShades = new BackdropShades();
  @State private incoming: BackdropShades = new BackdropShades();
  @State private incomingOpacity: number = 0;
  private fade: BackdropTransition = new BackdropTransition();
  private ready: boolean = false;

  aboutToAppear(): void {
    this.front = this.shades.copy();
    this.incoming = this.shades.copy();
    this.incomingOpacity = 0;
    this.ready = true;
  }

  private onShadesChanged(): void {
    if (!this.ready) { return; }
    const plan: FadePlan = this.fade.begin(this.shades, this.incoming, this.front, this.incomingOpacity);
    if (!plan.animate) { return; }
    const version = plan.version;
    // A target that arrives mid-fade keeps the current blend position; only a
    // fresh fade starts from zero. Either way the old onFinish is invalidated.
    if (!plan.continuing) { this.incomingOpacity = 0; }
    this.incoming = this.shades.copy();
    animateTo({
      duration: plan.continuing ? 320 : 400,
      curve: Curve.EaseInOut,
      onFinish: () => {
        if (!this.fade.finish(version)) { return; }
        this.front = this.incoming;
        this.incomingOpacity = 0;
      }
    }, () => {
      this.incomingOpacity = 1;
    });
  }

  build() {
    Stack() {
      Column()
        .width('100%').height('100%')
        .linearGradient({
          angle: 180,
          colors: [[this.front.top, 0], [this.front.middle, 0.55], [this.front.bottom, 1]]
        })
      Column()
        .width('100%').height('100%')
        .opacity(this.incomingOpacity)
        .linearGradient({
          angle: 180,
          colors: [[this.incoming.top, 0], [this.incoming.middle, 0.55], [this.incoming.bottom, 1]]
        })
    }
    .width('100%').height('100%')
    .hitTestBehavior(HitTestMode.None)
  }
}
