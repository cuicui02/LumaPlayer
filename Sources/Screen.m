#define GL_SILENCE_DEPRECATION
#import "Screen.h"
#import <OpenGL/gl3.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <mpv/render_gl.h>
#include <stdatomic.h>

static void *symbol(void *ctx, const char *name) {
  return dlsym(RTLD_DEFAULT, name);
}
static mpv_handle *makePlayer(BOOL thumb) {
  mpv_handle *p = mpv_create();
  if (!p)
    return NULL;
  mpv_set_option_string(p, "config", "no");
  mpv_set_option_string(p, "load-scripts", "no");
  mpv_set_option_string(p, "ytdl", "no");
  mpv_set_option_string(p, "input-default-bindings", "no");
  mpv_set_option_string(p, "access-references", "no");
  mpv_set_option_string(p, "autoload-files", "no");
  mpv_set_option_string(p, "vo", thumb ? "image" : "libmpv");
  mpv_set_option_string(p, "hwdec", thumb ? "no" : "videotoolbox,auto-safe");
  if (!thumb) {
    mpv_set_option_string(p, "keep-open", "yes");
    mpv_set_option_string(p, "audio-buffer", "0.5");
    mpv_set_option_string(p, "sub-auto", "exact");
    mpv_set_option_string(p, "osd-level", "0");
  }
  return p;
}
@interface CinemaLayer : CAOpenGLLayer
@property(nonatomic, strong) NSOpenGLContext *gl;
@property(nonatomic, strong) NSOpenGLPixelFormat *format;
@property(nonatomic, assign) mpv_render_context *renderer;
@property(atomic) GLint redBits;
@end
@implementation CinemaLayer
- (CGLContextObj)copyCGLContextForPixelFormat:(CGLPixelFormatObj)pf {
  return CGLRetainContext(self.gl.CGLContextObj);
}
- (CGLPixelFormatObj)copyCGLPixelFormatForDisplayMask:(uint32_t)mask {
  return CGLRetainPixelFormat(self.format.CGLPixelFormatObj);
}
- (void)drawInCGLContext:(CGLContextObj)ctx
             pixelFormat:(CGLPixelFormatObj)pf
            forLayerTime:(CFTimeInterval)t
             displayTime:(const CVTimeStamp *)ts {
  CGLSetCurrentContext(ctx);
  if (_renderer) {
    GLint size[4] = {0}, fbo = 0;
    glGetIntegerv(GL_VIEWPORT, size);
    glGetIntegerv(GL_FRAMEBUFFER_BINDING, &fbo);
    if (fbo && !self.redBits) {
      GLint bits = 0;
      glGetFramebufferAttachmentParameteriv(
          GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
          GL_FRAMEBUFFER_ATTACHMENT_RED_SIZE, &bits);
      self.redBits = bits;
    }
    mpv_opengl_fbo fb = {fbo, size[2], size[3], 0};
    int flip = 1, block = 0;
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_OPENGL_FBO, &fb},
        {MPV_RENDER_PARAM_FLIP_Y, &flip},
        {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block},
        {0}};
    mpv_render_context_update(_renderer);
    mpv_render_context_render(_renderer, params);
  }
  [super drawInCGLContext:ctx pixelFormat:pf forLayerTime:t displayTime:ts];
  if (_renderer)
    mpv_render_context_report_swap(_renderer);
}
@end
@implementation FilmView {
  CinemaLayer *_surface;
  mpv_handle *_mpv;
  mpv_render_context *_render;
  atomic_bool _pending;
}
static void updateFrame(void *ctx) {
  FilmView *view = (__bridge FilmView *)ctx;
  if (atomic_exchange(&view->_pending, true))
    return;
  dispatch_async(dispatch_get_main_queue(), ^{
    atomic_store(&view->_pending, false);
    if (view.window && view->_render)
      [view->_surface setNeedsDisplay];
  });
}
- (instancetype)init {
  NSOpenGLPixelFormatAttribute attrs[] = {NSOpenGLPFAOpenGLProfile,
                                          NSOpenGLProfileVersion3_2Core,
                                          NSOpenGLPFAAccelerated,
                                          NSOpenGLPFADoubleBuffer,
                                          NSOpenGLPFAColorSize,
                                          24,
                                          0};
  NSOpenGLPixelFormat *fmt =
      [[NSOpenGLPixelFormat alloc] initWithAttributes:attrs];
  if ((self = [super initWithFrame:NSMakeRect(0, 0, 800, 450)])) {
    _surface = [CinemaLayer layer];
    NSOpenGLPixelFormatAttribute wide[] = {NSOpenGLPFAOpenGLProfile,
                                           NSOpenGLProfileVersion3_2Core,
                                           NSOpenGLPFAAccelerated,
                                           NSOpenGLPFADoubleBuffer,
                                           NSOpenGLPFAColorFloat,
                                           NSOpenGLPFAColorSize,
                                           64,
                                           NSOpenGLPFAAlphaSize,
                                           16,
                                           0};
    NSOpenGLPixelFormat *high =
        [[NSOpenGLPixelFormat alloc] initWithAttributes:wide];
    if (high)
      fmt = high;
    _surface.format = fmt;
    _surface.gl = [[NSOpenGLContext alloc] initWithFormat:fmt shareContext:nil];
    if (!_surface.gl)
      return self;
    if (high)
      _surface.contentsFormat = kCAContentsFormatRGBA16Float;
    _surface.opaque = YES;
    _surface.needsDisplayOnBoundsChange = YES;
    _surface.asynchronous = NO;
    self.layer = _surface;
    self.wantsLayer = YES;
    _mpv = makePlayer(NO);
    if (!_mpv || mpv_initialize(_mpv) < 0) {
      [self shutdown];
      return self;
    }
    [_surface.gl makeCurrentContext];
#ifdef LUMA_TEST
    mpv_request_log_messages(_mpv, "warn");
#endif
    mpv_opengl_init_params gl = {symbol, NULL};
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_OPENGL},
        {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl},
        {0}};
    if (mpv_render_context_create(&_render, _mpv, params) < 0) {
      [self shutdown];
      return self;
    }
    _surface.renderer = _render;
    mpv_render_context_set_update_callback(_render, updateFrame,
                                           (__bridge void *)self);
    [NSOpenGLContext clearCurrentContext];
  }
  return self;
}
- (BOOL)available {
  return _render != NULL;
}
- (NSInteger)surfaceBits {
  return _surface.redBits;
}
- (BOOL)extendedOutput {
  return _surface.wantsExtendedDynamicRangeContent;
}
- (BOOL)configureOutput:(NSString *)primaries {
  BOOL hdr = primaries.length > 0;
  if (hdr &&
      ![_surface.contentsFormat isEqualToString:kCAContentsFormatRGBA16Float])
    return NO;
  CFStringRef space = hdr ? ([primaries isEqualToString:@"display-p3"]
                                 ? kCGColorSpaceDisplayP3_PQ
                                 : kCGColorSpaceITUR_2100_PQ)
                          : kCGColorSpaceSRGB;
  CGColorSpaceRef cs = CGColorSpaceCreateWithName(space);
  if (!cs)
    return NO;
  // The layer's transfer function must agree with the RGB signal from mpv.
  BOOL ok = [self write:@"target-prim" value:hdr ? primaries : @"bt.709"] &&
            [self write:@"target-trc" value:hdr ? @"pq" : @"srgb"];
  if (ok) {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _surface.colorspace = cs;
    _surface.wantsExtendedDynamicRangeContent = hdr;
    _surface.redBits = 0;
    [_surface setNeedsDisplay];
    [CATransaction commit];
    ok = _surface.wantsExtendedDynamicRangeContent == hdr &&
         _surface.colorspace && CFEqual(_surface.colorspace, cs);
  }
  CGColorSpaceRelease(cs);
  return ok;
}
- (void)viewDidChangeBackingProperties {
  [super viewDidChangeBackingProperties];
  _surface.contentsScale = self.window.backingScaleFactor ?: 1.0;
  [_surface setNeedsDisplay];
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (self.window)
    [self viewDidChangeBackingProperties];
}
- (BOOL)send:(NSArray<NSString *> *)args {
  if (!_mpv || args.count >= 16)
    return NO;
  const char *argv[16] = {0};
  for (NSUInteger i = 0; i < args.count; i++)
    argv[i] = args[i].UTF8String;
  return mpv_command_async(_mpv, 1, argv) >= 0;
}
- (NSString *)read:(NSString *)prop {
  if (!_mpv)
    return nil;
  char *s = mpv_get_property_string(_mpv, prop.UTF8String);
  if (!s)
    return nil;
  NSString *v = [NSString stringWithUTF8String:s];
  mpv_free(s);
  return v;
}
- (BOOL)write:(NSString *)key value:(NSString *)val {
  return _mpv &&
         mpv_set_property_string(_mpv, key.UTF8String, val.UTF8String) >= 0;
}
- (NSArray<NSString *> *)poll {
  NSMutableArray *out = [NSMutableArray array];
  if (!_mpv)
    return out;
  for (;;) {
    mpv_event *e = mpv_wait_event(_mpv, 0);
    if (e->event_id == MPV_EVENT_NONE)
      break;
#ifdef LUMA_TEST
    if (e->event_id == MPV_EVENT_LOG_MESSAGE) {
      mpv_event_log_message *log = e->data;
      fprintf(stderr, "[%s] %s", log->prefix, log->text);
    }
#endif
    if (e->event_id == MPV_EVENT_VIDEO_RECONFIG)
      [out addObject:@"video"];
    if (e->event_id == MPV_EVENT_FILE_LOADED)
      [out addObject:@"loaded"];
    if (e->event_id == MPV_EVENT_END_FILE &&
        ((mpv_event_end_file *)e->data)->reason == MPV_END_FILE_REASON_ERROR)
      [out addObject:@"error"];
    if (e->event_id == MPV_EVENT_COMMAND_REPLY && e->error < 0)
      [out addObject:@"commandError"];
  }
  return out;
}
- (void)shutdown {
  if (_render) {
    [_surface.gl makeCurrentContext];
    mpv_render_context_set_update_callback(_render, NULL, NULL);
    _surface.renderer = NULL;
    mpv_render_context_free(_render);
    _render = NULL;
    [NSOpenGLContext clearCurrentContext];
  }
  if (_mpv) {
    mpv_terminate_destroy(_mpv);
    _mpv = NULL;
  }
}
@end

BOOL FilmThumbnail(NSString *source, NSString *target) {
  @autoreleasepool {
    mpv_handle *p = makePlayer(YES);
    if (!p)
      return NO;
    NSString *dir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    mpv_set_option_string(p, "audio", "no");
    mpv_set_option_string(p, "sub", "no");
    mpv_set_option_string(p, "start", "18%");
    // The nearest keyframe is enough for a cover and avoids decoding up to it.
    mpv_set_option_string(p, "hr-seek", "no");
    mpv_set_option_string(p, "frames", "1");
    mpv_set_option_string(p, "vf", "scale=960:-2");
    mpv_set_option_string(p, "vo-image-format", "jpg");
    mpv_set_option_string(p, "vo-image-outdir", dir.UTF8String);
    if (mpv_initialize(p) < 0) {
      mpv_destroy(p);
      return NO;
    }
    const char *args[] = {"loadfile", source.fileSystemRepresentation, NULL};
    mpv_command_async(p, 0, args);
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:12];
    while (until.timeIntervalSinceNow > 0) {
      mpv_event *ev = mpv_wait_event(p, .2);
      if (ev->event_id == MPV_EVENT_END_FILE ||
          ev->event_id == MPV_EVENT_SHUTDOWN)
        break;
    }
    mpv_terminate_destroy(p);
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL ok =
        [fm moveItemAtPath:[dir stringByAppendingPathComponent:@"00000001.jpg"]
                    toPath:target
                     error:nil];
    [fm removeItemAtPath:dir error:nil];
    return ok;
  }
}
