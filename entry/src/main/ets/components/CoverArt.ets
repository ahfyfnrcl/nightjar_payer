@Component
export struct CoverArt {
  @Prop @Watch('reset') source: string = '';
  @Prop edge: number = 92;
  @Prop radius: number = 8;
  @State private failed: boolean = false;

  private reset(): void { this.failed = false; }

  build() {
    Image(this.source && !this.failed ? this.source : $r('app.media.cover_dusk'))
      .width(this.edge).height(this.edge).objectFit(ImageFit.Cover)
      .borderRadius(this.radius).clip(true).onError(() => { this.failed = true; })
  }
}
