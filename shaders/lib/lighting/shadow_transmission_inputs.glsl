#ifndef LUCULENT_SHADOW_TRANSMISSION_INPUTS
#define LUCULENT_SHADOW_TRANSMISSION_INPUTS
// The nearest caster stores its optical transfer; opaque depth behind it
// prevents a stained pane from admitting light through a second solid.
uniform sampler2D shadowtex1;
uniform sampler2D shadowcolor0;
#endif
