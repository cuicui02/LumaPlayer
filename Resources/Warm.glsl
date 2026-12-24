//!HOOK MAIN
//!BIND HOOKED
//!DESC Luma - Warm
vec4 hook() {
    vec4 c = HOOKED_tex(HOOKED_pos);
    return vec4(c.rgb * vec3(1.025, 1.0, 0.955), c.a);
}
