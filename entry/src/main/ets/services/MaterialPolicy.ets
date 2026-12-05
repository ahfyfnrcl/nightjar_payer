import { hdsMaterial } from '@kit.UIDesignKit';

// Query the system policy rather than assuming every device/settings combination
// permits immersive materials. ADAPTIVE remains the system-controlled fallback.
export function navigationMaterialType(): hdsMaterial.MaterialType {
  try {
    const supported = hdsMaterial.getSystemMaterialTypes();
    if (supported.includes(hdsMaterial.MaterialType.IMMERSIVE)) {
      return hdsMaterial.MaterialType.IMMERSIVE;
    }
  } catch (_) {
    // Older implementations or constrained environments can reject the query.
  }
  return hdsMaterial.MaterialType.ADAPTIVE;
}
