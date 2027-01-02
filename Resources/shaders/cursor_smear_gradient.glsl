// rootshell: cursor-trail
// rootshell: cursor-local strip
// Adapted from KroneCorylus/ghostty-shader-playground @ 7295ebf, public/shaders/cursor_smear_gradient.glsl
// MIT, see GhosttyShaderPlayground-LICENSE.txt
// Original gradient contribution by PremModhaOfficial (https://github.com/PremModhaOfficial).
const float DURATION = 0.25;

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    #ifdef ROOTSHELL_CURSOR_PIXEL
    fragColor = ROOTSHELL_CURSOR_PIXEL;
    #else
    fragColor = texture(iChannel0, fragCoord / iResolution.xy);
    #endif
    float age = iTime - iTimeCursorChange;
    if (age < 0.0 || age >= DURATION ||
        min(iCurrentCursor.z, iCurrentCursor.w) <= 0.0 ||
        min(iPreviousCursor.z, iPreviousCursor.w) <= 0.0) return;

    vec2 delta = iPreviousCursor.xy - iCurrentCursor.xy;
    float travelSquared = dot(delta, delta);
    if (travelSquared < 0.25) return;

    vec2 halfSize = 0.5 * iCurrentCursor.zw;
    vec2 p = fragCoord - iCurrentCursor.xy - vec2(halfSize.x, -halfSize.y);
    vec2 outside = abs(p) - halfSize;

    float unit = max(iCurrentCursor.z, iCurrentCursor.w);
    float remaining = 1.0 - age / DURATION;

    // Limit long jumps and reject pixels outside the shrinking trail before shading.
    float travel = sqrt(travelSquared);
    vec2 axis = delta / travel;
    float reach = min(travel, 8.0 * unit) * remaining * remaining * remaining;
    vec2 extent = axis * (0.5 * reach);
    vec2 bounds = abs(p - extent) - abs(extent) - halfSize;

    if (max(bounds.x, bounds.y) >= 1.0) return;
    if (max(outside.x, outside.y) <= 0.0) return; // Keep the glyph and cursor intact.
    // A swept rectangle is the intersection of its bounds and a diagonal strip.
    // This also handles axial moves without any zero-length polygon edges.
    vec2 normal = vec2(-axis.y, axis.x);
    float side = dot(p, normal);
    float strip = abs(side) - dot(halfSize, abs(normal));
    float edge = max(strip, max(bounds.x, bounds.y));
    if (edge >= 1.0) return;

    float t = clamp(dot(p, axis) / max(reach, 0.5), 0.0, 1.0);
    float opacity = (1.0 - smoothstep(-1.0, 1.0, edge)) * remaining;

    vec3 gold = vec3(1.0, 0.843, 0.0);
    vec3 green = vec3(0.216, 1.0, 0.58);
    vec3 blue = vec3(0.0, 0.663, 1.0);
    float phase = fract(t + age / DURATION) * 3.0;
    vec3 color = phase < 1.0 ? mix(gold, green, phase)
               : phase < 2.0 ? mix(green, blue, phase - 1.0)
                             : mix(blue, gold, phase - 2.0);

    // Tint premultiplied terminal pixels without changing background transparency.
    fragColor.rgb = mix(fragColor.rgb, color * fragColor.a, opacity * iCurrentCursorColor.a);
}
