// rootshell: cursor-trail
// rootshell: cursor-local strip
// Adapted from KroneCorylus/ghostty-shader-playground @ 7295ebf, public/shaders/cursor_frozen.glsl
// MIT, see GhosttyShaderPlayground-LICENSE.txt
const float DURATION = 0.30;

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

    float radius = max(2.0, 0.24 * unit);
    if (max(bounds.x, bounds.y) >= radius) return;
    if (max(outside.x, outside.y) <= 0.0) return; // Keep the glyph and cursor intact.
    vec2 normal = vec2(-axis.y, axis.x);
    float width = dot(halfSize, abs(normal));

    float edge = max(abs(dot(p, normal)) - width, max(bounds.x, bounds.y));
    float glow = 1.0 - smoothstep(0.0, radius, edge);
    float core = 1.0 - smoothstep(-1.0, radius * 0.5, edge);
    vec3 color = mix(vec3(0.0, 0.0, 1.0), vec3(0.502, 0.98, 1.0), core);
    float opacity = glow * remaining;

    // Tint premultiplied terminal pixels without changing background transparency.
    fragColor.rgb = mix(fragColor.rgb, color * fragColor.a, opacity * iCurrentCursorColor.a);
}
