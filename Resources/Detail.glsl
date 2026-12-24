//!HOOK MAIN
//!BIND HOOKED
//!DESC Luma - bounded local detail

// Limit the correction to local brightness extrema and suppress enhancement
// in flat areas and at hard edges. Keep RGB ratios and leave alpha intact.
float luminance(vec3 v) { return dot(v, vec3(0.2126, 0.7152, 0.0722)); }
vec4 hook() {
    vec4 c = HOOKED_tex(HOOKED_pos);
    float y = luminance(c.rgb);
    vec4 n = vec4(luminance(HOOKED_texOff(vec2(-1,0)).rgb),
                  luminance(HOOKED_texOff(vec2( 1,0)).rgb),
                  luminance(HOOKED_texOff(vec2(0,-1)).rgb),
                  luminance(HOOKED_texOff(vec2(0, 1)).rgb));
    float lo = min(y, min(min(n.x,n.y),min(n.z,n.w)));
    float hi = max(y, max(max(n.x,n.y),max(n.z,n.w)));
    float span = hi-lo;
    float gain = 0.48 * smoothstep(0.012,0.07,span) * (1.0-smoothstep(0.20,0.53,span));
    float delta = clamp(gain*(y-dot(n,vec4(0.25))),-0.026,0.026);
    c.rgb *= 1.0+(clamp(y+delta,lo,hi)-y)/max(y,0.06);
    return c;
}
