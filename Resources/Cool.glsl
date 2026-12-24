//!HOOK MAIN
//!BIND HOOKED
//!DESC Luma - Cool
vec4 hook() {
    vec4 c = HOOKED_tex(HOOKED_pos);
    return vec4(c.rgb * vec3(0.965, 1.0, 1.035), c.a);
}
