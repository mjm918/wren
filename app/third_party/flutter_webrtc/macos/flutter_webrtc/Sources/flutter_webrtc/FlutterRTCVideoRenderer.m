#import "FlutterRTCVideoRenderer.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreGraphics/CGImage.h>
#import <WebRTC/RTCYUVHelper.h>
#import <WebRTC/RTCYUVPlanarBuffer.h>
#import <WebRTC/WebRTC.h>

#import <objc/runtime.h>

#import "FlutterWebRTCPlugin.h"
#import <os/lock.h>

// Wren's change (see PATCH.md): a frame that comes while the one before it is
// not drawn yet waits for the next redraw. It used to be thrown away, which
// cost up to a third of the frames of a fast video. Frames are also made
// ready on a queue of their own, in a second picture, so the decoder is not
// held up and the picture the app is drawing is never written over.
@implementation FlutterRTCVideoRenderer {
  CGSize _frameSize;
  CGSize _renderSize;
  // Two pictures, used in turn: the app's drawing holds one while the next
  // frame is made ready in the other.
  CVPixelBufferRef _buffers[2];
  // The picture that is ready and not yet taken by the drawing. -1: none.
  int _ready;
  // The picture the drawing took last. -1: none.
  int _held;
  // A frame is being made ready on `_work`.
  bool _converting;
  // The newest frame that came while another one was not drawn yet.
  RTCVideoFrame* _waiting;
  // Goes up when the pictures are made anew, so late work is not used.
  unsigned _generation;
  dispatch_queue_t _work;
  RTCVideoRotation _rotation;
  FlutterEventChannel* _eventChannel;
  bool _isFirstFrameRendered;
  os_unfair_lock _lock;
}

@synthesize textureId = _textureId;
@synthesize registry = _registry;
@synthesize eventSink = _eventSink;
@synthesize videoTrack = _videoTrack;

- (instancetype)initWithTextureRegistry:(id<FlutterTextureRegistry>)registry
                              messenger:(NSObject<FlutterBinaryMessenger>*)messenger {
  self = [super init];
  if (self) {
    _lock = OS_UNFAIR_LOCK_INIT;
    _isFirstFrameRendered = false;
    _frameSize = CGSizeZero;
    _renderSize = CGSizeZero;
    _rotation = -1;
    _registry = registry;
    _buffers[0] = nil;
    _buffers[1] = nil;
    _ready = -1;
    _held = -1;
    _converting = false;
    _waiting = nil;
    _generation = 0;
    _work = dispatch_queue_create(
        "FlutterRTCVideoRenderer.frames",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    _eventSink = nil;
    _rotation = -1;
    _textureId = [registry registerTexture:self];
    /*Create Event Channel.*/
    _eventChannel = [FlutterEventChannel
        eventChannelWithName:[NSString stringWithFormat:@"FlutterWebRTC/Texture%lld", _textureId]
             binaryMessenger:messenger];
    [_eventChannel setStreamHandler:self];
  }
  return self;
}

- (CVPixelBufferRef)copyPixelBuffer {
  CVPixelBufferRef buffer = nil;
  RTCVideoFrame* next = nil;
  os_unfair_lock_lock(&_lock);
  if (_ready >= 0 && _buffers[_ready] != nil) {
    buffer = CVBufferRetain(_buffers[_ready]);
    _held = _ready;
    _ready = -1;
    // A frame that came in the meantime is made ready now, for the next redraw.
    if (_waiting != nil && !_converting) {
      next = _waiting;
      _waiting = nil;
      _converting = true;
    }
  }
  os_unfair_lock_unlock(&_lock);
  if (next != nil) {
    [self makeReady:next];
  }
  return buffer;
}

/// Forgets the pictures and what waits for them. Call with the lock held.
/// Gives back the frame that waited, to let go of after the lock.
- (RTCVideoFrame*)dropPicturesLocked {
  for (int i = 0; i < 2; i++) {
    if (_buffers[i]) {
      CVBufferRelease(_buffers[i]);
      _buffers[i] = nil;
    }
  }
  _ready = -1;
  _held = -1;
  _generation++;
  RTCVideoFrame* waited = _waiting;
  _waiting = nil;
  return waited;
}

- (void)makeReady:(RTCVideoFrame*)frame {
  __weak FlutterRTCVideoRenderer* weakSelf = self;
  dispatch_async(_work, ^{
    [weakSelf convert:frame];
  });
}

/// Runs on `_work`, one frame at a time. `_converting` is true all the while.
- (void)convert:(RTCVideoFrame*)frame {
  os_unfair_lock_lock(&_lock);
  // Never the picture the drawing holds.
  const int target = _held == 0 ? 1 : 0;
  CVPixelBufferRef buffer = _buffers[target] ? CVBufferRetain(_buffers[target]) : nil;
  const unsigned generation = _generation;
  os_unfair_lock_unlock(&_lock);

  BOOL done = NO;
  if (buffer != nil) {
    done = [self copyI420ToCVPixelBuffer:buffer withFrame:frame];
    CVBufferRelease(buffer);
  }

  RTCVideoFrame* next = nil;
  os_unfair_lock_lock(&_lock);
  if (done && generation == _generation && _videoTrack != nil) {
    _ready = target;
    if (_textureId != -1) {
      [_registry textureFrameAvailable:_textureId];
    }
  }
  if (_ready < 0 && _waiting != nil) {
    // This one could not be used (the size changed under it): go on with the
    // one that waits.
    next = _waiting;
    _waiting = nil;
  } else {
    _converting = false;
  }
  os_unfair_lock_unlock(&_lock);
  if (next != nil) {
    [self makeReady:next];
  }
}

- (void)dispose {
  [_eventChannel setStreamHandler:nil];
  _eventChannel = nil;
  os_unfair_lock_lock(&_lock);
  [_registry unregisterTexture:_textureId];
  _textureId = -1;
  RTCVideoFrame* waited = [self dropPicturesLocked];
  os_unfair_lock_unlock(&_lock);
  waited = nil;
}

- (void)setVideoTrack:(RTCVideoTrack*)videoTrack {
  RTCVideoTrack* oldValue = self.videoTrack;
  if (oldValue != videoTrack) {
    os_unfair_lock_lock(&_lock);
    _videoTrack = videoTrack;
    os_unfair_lock_unlock(&_lock);
    _isFirstFrameRendered = false;
    if (oldValue) {
      [oldValue removeRenderer:self];
    }
    _frameSize = CGSizeZero;
    _renderSize = CGSizeZero;
    _rotation = -1;
    if (videoTrack) {
      [videoTrack addRenderer:self];
    }
  }
}

- (id<RTCI420Buffer>)correctRotation:(const id<RTCI420Buffer>)src
                        withRotation:(RTCVideoRotation)rotation {
  int rotated_width = src.width;
  int rotated_height = src.height;

  if (rotation == RTCVideoRotation_90 || rotation == RTCVideoRotation_270) {
    int temp = rotated_width;
    rotated_width = rotated_height;
    rotated_height = temp;
  }

  id<RTCI420Buffer> buffer = [[RTCI420Buffer alloc] initWithWidth:rotated_width
                                                           height:rotated_height];

  [RTCYUVHelper I420Rotate:src.dataY
                srcStrideY:src.strideY
                      srcU:src.dataU
                srcStrideU:src.strideU
                      srcV:src.dataV
                srcStrideV:src.strideV
                      dstY:(uint8_t*)buffer.dataY
                dstStrideY:buffer.strideY
                      dstU:(uint8_t*)buffer.dataU
                dstStrideU:buffer.strideU
                      dstV:(uint8_t*)buffer.dataV
                dstStrideV:buffer.strideV
                     width:src.width
                    height:src.height
                      mode:rotation];

  return buffer;
}

/// NO when the frame does not fit the picture (its size changed since).
- (BOOL)copyI420ToCVPixelBuffer:(CVPixelBufferRef)outputPixelBuffer
                      withFrame:(RTCVideoFrame*)frame {
  id<RTCI420Buffer> i420Buffer = [frame.buffer toI420];
  // An upright frame needs no turning: that was one more copy of every frame.
  if (frame.rotation != RTCVideoRotation_0) {
    i420Buffer = [self correctRotation:i420Buffer withRotation:frame.rotation];
  }
  if (i420Buffer.width != (int)CVPixelBufferGetWidth(outputPixelBuffer) ||
      i420Buffer.height != (int)CVPixelBufferGetHeight(outputPixelBuffer)) {
    return NO;
  }
  CVPixelBufferLockBaseAddress(outputPixelBuffer, 0);

  const OSType pixelFormat = CVPixelBufferGetPixelFormatType(outputPixelBuffer);
  if (pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
      pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
    // NV12
    uint8_t* dstY = CVPixelBufferGetBaseAddressOfPlane(outputPixelBuffer, 0);
    const size_t dstYStride = CVPixelBufferGetBytesPerRowOfPlane(outputPixelBuffer, 0);
    uint8_t* dstUV = CVPixelBufferGetBaseAddressOfPlane(outputPixelBuffer, 1);
    const size_t dstUVStride = CVPixelBufferGetBytesPerRowOfPlane(outputPixelBuffer, 1);

    [RTCYUVHelper I420ToNV12:i420Buffer.dataY
                  srcStrideY:i420Buffer.strideY
                        srcU:i420Buffer.dataU
                  srcStrideU:i420Buffer.strideU
                        srcV:i420Buffer.dataV
                  srcStrideV:i420Buffer.strideV
                        dstY:dstY
                  dstStrideY:(int)dstYStride
                       dstUV:dstUV
                 dstStrideUV:(int)dstUVStride
                       width:i420Buffer.width
                      height:i420Buffer.height];

  } else {
    uint8_t* dst = CVPixelBufferGetBaseAddress(outputPixelBuffer);
    const size_t bytesPerRow = CVPixelBufferGetBytesPerRow(outputPixelBuffer);

    if (pixelFormat == kCVPixelFormatType_32BGRA) {
      // Corresponds to libyuv::FOURCC_ARGB

      [RTCYUVHelper I420ToARGB:i420Buffer.dataY
                    srcStrideY:i420Buffer.strideY
                          srcU:i420Buffer.dataU
                    srcStrideU:i420Buffer.strideU
                          srcV:i420Buffer.dataV
                    srcStrideV:i420Buffer.strideV
                       dstARGB:dst
                 dstStrideARGB:(int)bytesPerRow
                         width:i420Buffer.width
                        height:i420Buffer.height];

    } else if (pixelFormat == kCVPixelFormatType_32ARGB) {
      // Corresponds to libyuv::FOURCC_BGRA
      [RTCYUVHelper I420ToBGRA:i420Buffer.dataY
                    srcStrideY:i420Buffer.strideY
                          srcU:i420Buffer.dataU
                    srcStrideU:i420Buffer.strideU
                          srcV:i420Buffer.dataV
                    srcStrideV:i420Buffer.strideV
                       dstBGRA:dst
                 dstStrideBGRA:(int)bytesPerRow
                         width:i420Buffer.width
                        height:i420Buffer.height];
    }
  }

  CVPixelBufferUnlockBaseAddress(outputPixelBuffer, 0);
  return YES;
}

#pragma mark - RTCVideoRenderer methods
- (void)renderFrame:(RTCVideoFrame*)frame {

  BOOL start = NO;
  RTCVideoFrame* givenUp = nil;
  os_unfair_lock_lock(&_lock);
  if(_videoTrack == nil) {
    os_unfair_lock_unlock(&_lock);
    return;
  }
  if (_buffers[0] != nil) {
    if (_ready < 0 && !_converting) {
      _converting = true;
      start = YES;
    } else {
      // The one before is not drawn yet. This one waits for the next redraw;
      // an older one that still waited is given up.
      givenUp = _waiting;
      _waiting = frame;
    }
  }
  os_unfair_lock_unlock(&_lock);
  givenUp = nil;
  if (start) {
    [self makeReady:frame];
  }

  // Frames arrive on a decoder thread and this block runs later on the main
  // queue, so the renderer may already have been disposed and freed by the
  // time it runs. The weak reference is then nil and must not be dereferenced.
  __weak FlutterRTCVideoRenderer* weakSelf = self;
  if (_renderSize.width != frame.width || _renderSize.height != frame.height) {
    dispatch_async(dispatch_get_main_queue(), ^{
      FlutterRTCVideoRenderer* strongSelf = weakSelf;
      if (strongSelf != nil && strongSelf.eventSink) {
        strongSelf.eventSink(@{
          @"event" : @"didTextureChangeVideoSize",
          @"id" : @(strongSelf.textureId),
          @"width" : @(frame.width),
          @"height" : @(frame.height),
        });
      }
    });
    _renderSize = CGSizeMake(frame.width, frame.height);
  }

  if (frame.rotation != _rotation) {
    dispatch_async(dispatch_get_main_queue(), ^{
      FlutterRTCVideoRenderer* strongSelf = weakSelf;
      if (strongSelf != nil && strongSelf.eventSink) {
        strongSelf.eventSink(@{
          @"event" : @"didTextureChangeRotation",
          @"id" : @(strongSelf.textureId),
          @"rotation" : @(frame.rotation),
        });
      }
    });

    _rotation = frame.rotation;
  }

  // Notify Flutter once the first frame has been rendered.
  if (!_isFirstFrameRendered) {
    dispatch_async(dispatch_get_main_queue(), ^{
      FlutterRTCVideoRenderer* strongSelf = weakSelf;
      if (strongSelf == nil || strongSelf->_isFirstFrameRendered) {
        return;
      }
      if (strongSelf.eventSink) {
        strongSelf.eventSink(@{@"event" : @"didFirstFrameRendered"});
        strongSelf->_isFirstFrameRendered = true;
      }
    });
  }
}

/**
 * Sets the size of the video frame to render.
 *
 * @param size The size of the video frame to render.
 */
- (void)setSize:(CGSize)size {
  RTCVideoFrame* waited = nil;
  os_unfair_lock_lock(&_lock);
  if (size.width != _frameSize.width || size.height != _frameSize.height) {
    waited = [self dropPicturesLocked];
    NSDictionary* pixelAttributes = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
    for (int i = 0; i < 2; i++) {
      CVPixelBufferCreate(kCFAllocatorDefault, size.width, size.height, kCVPixelFormatType_32BGRA,
                          (__bridge CFDictionaryRef)(pixelAttributes), &_buffers[i]);
    }
    _frameSize = size;
  }
  os_unfair_lock_unlock(&_lock);
  waited = nil;
}

#pragma mark - FlutterStreamHandler methods

- (FlutterError* _Nullable)onCancelWithArguments:(id _Nullable)arguments {
  _eventSink = nil;
  return nil;
}

- (FlutterError* _Nullable)onListenWithArguments:(id _Nullable)arguments
                                       eventSink:(nonnull FlutterEventSink)sink {
  _eventSink = sink;
  return nil;
}
@end

@implementation FlutterWebRTCPlugin (FlutterVideoRendererManager)

- (FlutterRTCVideoRenderer*)createWithTextureRegistry:(id<FlutterTextureRegistry>)registry
                                            messenger:(NSObject<FlutterBinaryMessenger>*)messenger {
  return [[FlutterRTCVideoRenderer alloc] initWithTextureRegistry:registry messenger:messenger];
}

- (void)rendererSetSrcObject:(FlutterRTCVideoRenderer*)renderer stream:(RTCVideoTrack*)videoTrack {
  renderer.videoTrack = videoTrack;
}
@end
