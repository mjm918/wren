// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'core.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$AppEventUpdate {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is AppEventUpdate);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'AppEventUpdate()';
}


}

/// @nodoc
class $AppEventUpdateCopyWith<$Res>  {
$AppEventUpdateCopyWith(AppEventUpdate _, $Res Function(AppEventUpdate) __);
}


/// Adds pattern-matching-related methods to [AppEventUpdate].
extension AppEventUpdatePatterns on AppEventUpdate {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( AppEventUpdate_Added value)?  added,TResult Function( AppEventUpdate_Redacted value)?  redacted,required TResult orElse(),}){
final _that = this;
switch (_that) {
case AppEventUpdate_Added() when added != null:
return added(_that);case AppEventUpdate_Redacted() when redacted != null:
return redacted(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( AppEventUpdate_Added value)  added,required TResult Function( AppEventUpdate_Redacted value)  redacted,}){
final _that = this;
switch (_that) {
case AppEventUpdate_Added():
return added(_that);case AppEventUpdate_Redacted():
return redacted(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( AppEventUpdate_Added value)?  added,TResult? Function( AppEventUpdate_Redacted value)?  redacted,}){
final _that = this;
switch (_that) {
case AppEventUpdate_Added() when added != null:
return added(_that);case AppEventUpdate_Redacted() when redacted != null:
return redacted(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( AppEvent field0)?  added,TResult Function( String eventId)?  redacted,required TResult orElse(),}) {final _that = this;
switch (_that) {
case AppEventUpdate_Added() when added != null:
return added(_that.field0);case AppEventUpdate_Redacted() when redacted != null:
return redacted(_that.eventId);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( AppEvent field0)  added,required TResult Function( String eventId)  redacted,}) {final _that = this;
switch (_that) {
case AppEventUpdate_Added():
return added(_that.field0);case AppEventUpdate_Redacted():
return redacted(_that.eventId);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( AppEvent field0)?  added,TResult? Function( String eventId)?  redacted,}) {final _that = this;
switch (_that) {
case AppEventUpdate_Added() when added != null:
return added(_that.field0);case AppEventUpdate_Redacted() when redacted != null:
return redacted(_that.eventId);case _:
  return null;

}
}

}

/// @nodoc


class AppEventUpdate_Added extends AppEventUpdate {
  const AppEventUpdate_Added(this.field0): super._();
  

 final  AppEvent field0;

/// Create a copy of AppEventUpdate
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$AppEventUpdate_AddedCopyWith<AppEventUpdate_Added> get copyWith => _$AppEventUpdate_AddedCopyWithImpl<AppEventUpdate_Added>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is AppEventUpdate_Added&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode => Object.hash(runtimeType,field0);

@override
String toString() {
  return 'AppEventUpdate.added(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $AppEventUpdate_AddedCopyWith<$Res> implements $AppEventUpdateCopyWith<$Res> {
  factory $AppEventUpdate_AddedCopyWith(AppEventUpdate_Added value, $Res Function(AppEventUpdate_Added) _then) = _$AppEventUpdate_AddedCopyWithImpl;
@useResult
$Res call({
 AppEvent field0
});




}
/// @nodoc
class _$AppEventUpdate_AddedCopyWithImpl<$Res>
    implements $AppEventUpdate_AddedCopyWith<$Res> {
  _$AppEventUpdate_AddedCopyWithImpl(this._self, this._then);

  final AppEventUpdate_Added _self;
  final $Res Function(AppEventUpdate_Added) _then;

/// Create a copy of AppEventUpdate
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(AppEventUpdate_Added(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as AppEvent,
  ));
}


}

/// @nodoc


class AppEventUpdate_Redacted extends AppEventUpdate {
  const AppEventUpdate_Redacted({required this.eventId}): super._();
  

 final  String eventId;

/// Create a copy of AppEventUpdate
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$AppEventUpdate_RedactedCopyWith<AppEventUpdate_Redacted> get copyWith => _$AppEventUpdate_RedactedCopyWithImpl<AppEventUpdate_Redacted>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is AppEventUpdate_Redacted&&(identical(other.eventId, eventId) || other.eventId == eventId));
}


@override
int get hashCode => Object.hash(runtimeType,eventId);

@override
String toString() {
  return 'AppEventUpdate.redacted(eventId: $eventId)';
}


}

/// @nodoc
abstract mixin class $AppEventUpdate_RedactedCopyWith<$Res> implements $AppEventUpdateCopyWith<$Res> {
  factory $AppEventUpdate_RedactedCopyWith(AppEventUpdate_Redacted value, $Res Function(AppEventUpdate_Redacted) _then) = _$AppEventUpdate_RedactedCopyWithImpl;
@useResult
$Res call({
 String eventId
});




}
/// @nodoc
class _$AppEventUpdate_RedactedCopyWithImpl<$Res>
    implements $AppEventUpdate_RedactedCopyWith<$Res> {
  _$AppEventUpdate_RedactedCopyWithImpl(this._self, this._then);

  final AppEventUpdate_Redacted _self;
  final $Res Function(AppEventUpdate_Redacted) _then;

/// Create a copy of AppEventUpdate
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? eventId = null,}) {
  return _then(AppEventUpdate_Redacted(
eventId: null == eventId ? _self.eventId : eventId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc
mixin _$MessageContent {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is MessageContent);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'MessageContent()';
}


}

/// @nodoc
class $MessageContentCopyWith<$Res>  {
$MessageContentCopyWith(MessageContent _, $Res Function(MessageContent) __);
}


/// Adds pattern-matching-related methods to [MessageContent].
extension MessageContentPatterns on MessageContent {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( MessageContent_Text value)?  text,TResult Function( MessageContent_Emote value)?  emote,TResult Function( MessageContent_Image value)?  image,TResult Function( MessageContent_File value)?  file,TResult Function( MessageContent_Voice value)?  voice,TResult Function( MessageContent_Video value)?  video,TResult Function( MessageContent_Redacted value)?  redacted,TResult Function( MessageContent_UnableToDecrypt value)?  unableToDecrypt,TResult Function( MessageContent_Unsupported value)?  unsupported,required TResult orElse(),}){
final _that = this;
switch (_that) {
case MessageContent_Text() when text != null:
return text(_that);case MessageContent_Emote() when emote != null:
return emote(_that);case MessageContent_Image() when image != null:
return image(_that);case MessageContent_File() when file != null:
return file(_that);case MessageContent_Voice() when voice != null:
return voice(_that);case MessageContent_Video() when video != null:
return video(_that);case MessageContent_Redacted() when redacted != null:
return redacted(_that);case MessageContent_UnableToDecrypt() when unableToDecrypt != null:
return unableToDecrypt(_that);case MessageContent_Unsupported() when unsupported != null:
return unsupported(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( MessageContent_Text value)  text,required TResult Function( MessageContent_Emote value)  emote,required TResult Function( MessageContent_Image value)  image,required TResult Function( MessageContent_File value)  file,required TResult Function( MessageContent_Voice value)  voice,required TResult Function( MessageContent_Video value)  video,required TResult Function( MessageContent_Redacted value)  redacted,required TResult Function( MessageContent_UnableToDecrypt value)  unableToDecrypt,required TResult Function( MessageContent_Unsupported value)  unsupported,}){
final _that = this;
switch (_that) {
case MessageContent_Text():
return text(_that);case MessageContent_Emote():
return emote(_that);case MessageContent_Image():
return image(_that);case MessageContent_File():
return file(_that);case MessageContent_Voice():
return voice(_that);case MessageContent_Video():
return video(_that);case MessageContent_Redacted():
return redacted(_that);case MessageContent_UnableToDecrypt():
return unableToDecrypt(_that);case MessageContent_Unsupported():
return unsupported(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( MessageContent_Text value)?  text,TResult? Function( MessageContent_Emote value)?  emote,TResult? Function( MessageContent_Image value)?  image,TResult? Function( MessageContent_File value)?  file,TResult? Function( MessageContent_Voice value)?  voice,TResult? Function( MessageContent_Video value)?  video,TResult? Function( MessageContent_Redacted value)?  redacted,TResult? Function( MessageContent_UnableToDecrypt value)?  unableToDecrypt,TResult? Function( MessageContent_Unsupported value)?  unsupported,}){
final _that = this;
switch (_that) {
case MessageContent_Text() when text != null:
return text(_that);case MessageContent_Emote() when emote != null:
return emote(_that);case MessageContent_Image() when image != null:
return image(_that);case MessageContent_File() when file != null:
return file(_that);case MessageContent_Voice() when voice != null:
return voice(_that);case MessageContent_Video() when video != null:
return video(_that);case MessageContent_Redacted() when redacted != null:
return redacted(_that);case MessageContent_UnableToDecrypt() when unableToDecrypt != null:
return unableToDecrypt(_that);case MessageContent_Unsupported() when unsupported != null:
return unsupported(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( String body,  String? html)?  text,TResult Function( String body)?  emote,TResult Function( String name,  String? caption,  String mxcOrSourceJson,  int? width,  int? height,  BigInt? size)?  image,TResult Function( String name,  String? caption,  String? mime,  BigInt? size,  String sourceJson)?  file,TResult Function( BigInt durationMs,  Uint16List waveform,  bool isVoiceMessage,  String name,  String sourceJson,  String? mime)?  voice,TResult Function( String name,  String? caption,  BigInt? durationMs,  int? width,  int? height,  BigInt? size,  String? mime,  String sourceJson)?  video,TResult Function()?  redacted,TResult Function()?  unableToDecrypt,TResult Function( String kind)?  unsupported,required TResult orElse(),}) {final _that = this;
switch (_that) {
case MessageContent_Text() when text != null:
return text(_that.body,_that.html);case MessageContent_Emote() when emote != null:
return emote(_that.body);case MessageContent_Image() when image != null:
return image(_that.name,_that.caption,_that.mxcOrSourceJson,_that.width,_that.height,_that.size);case MessageContent_File() when file != null:
return file(_that.name,_that.caption,_that.mime,_that.size,_that.sourceJson);case MessageContent_Voice() when voice != null:
return voice(_that.durationMs,_that.waveform,_that.isVoiceMessage,_that.name,_that.sourceJson,_that.mime);case MessageContent_Video() when video != null:
return video(_that.name,_that.caption,_that.durationMs,_that.width,_that.height,_that.size,_that.mime,_that.sourceJson);case MessageContent_Redacted() when redacted != null:
return redacted();case MessageContent_UnableToDecrypt() when unableToDecrypt != null:
return unableToDecrypt();case MessageContent_Unsupported() when unsupported != null:
return unsupported(_that.kind);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( String body,  String? html)  text,required TResult Function( String body)  emote,required TResult Function( String name,  String? caption,  String mxcOrSourceJson,  int? width,  int? height,  BigInt? size)  image,required TResult Function( String name,  String? caption,  String? mime,  BigInt? size,  String sourceJson)  file,required TResult Function( BigInt durationMs,  Uint16List waveform,  bool isVoiceMessage,  String name,  String sourceJson,  String? mime)  voice,required TResult Function( String name,  String? caption,  BigInt? durationMs,  int? width,  int? height,  BigInt? size,  String? mime,  String sourceJson)  video,required TResult Function()  redacted,required TResult Function()  unableToDecrypt,required TResult Function( String kind)  unsupported,}) {final _that = this;
switch (_that) {
case MessageContent_Text():
return text(_that.body,_that.html);case MessageContent_Emote():
return emote(_that.body);case MessageContent_Image():
return image(_that.name,_that.caption,_that.mxcOrSourceJson,_that.width,_that.height,_that.size);case MessageContent_File():
return file(_that.name,_that.caption,_that.mime,_that.size,_that.sourceJson);case MessageContent_Voice():
return voice(_that.durationMs,_that.waveform,_that.isVoiceMessage,_that.name,_that.sourceJson,_that.mime);case MessageContent_Video():
return video(_that.name,_that.caption,_that.durationMs,_that.width,_that.height,_that.size,_that.mime,_that.sourceJson);case MessageContent_Redacted():
return redacted();case MessageContent_UnableToDecrypt():
return unableToDecrypt();case MessageContent_Unsupported():
return unsupported(_that.kind);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( String body,  String? html)?  text,TResult? Function( String body)?  emote,TResult? Function( String name,  String? caption,  String mxcOrSourceJson,  int? width,  int? height,  BigInt? size)?  image,TResult? Function( String name,  String? caption,  String? mime,  BigInt? size,  String sourceJson)?  file,TResult? Function( BigInt durationMs,  Uint16List waveform,  bool isVoiceMessage,  String name,  String sourceJson,  String? mime)?  voice,TResult? Function( String name,  String? caption,  BigInt? durationMs,  int? width,  int? height,  BigInt? size,  String? mime,  String sourceJson)?  video,TResult? Function()?  redacted,TResult? Function()?  unableToDecrypt,TResult? Function( String kind)?  unsupported,}) {final _that = this;
switch (_that) {
case MessageContent_Text() when text != null:
return text(_that.body,_that.html);case MessageContent_Emote() when emote != null:
return emote(_that.body);case MessageContent_Image() when image != null:
return image(_that.name,_that.caption,_that.mxcOrSourceJson,_that.width,_that.height,_that.size);case MessageContent_File() when file != null:
return file(_that.name,_that.caption,_that.mime,_that.size,_that.sourceJson);case MessageContent_Voice() when voice != null:
return voice(_that.durationMs,_that.waveform,_that.isVoiceMessage,_that.name,_that.sourceJson,_that.mime);case MessageContent_Video() when video != null:
return video(_that.name,_that.caption,_that.durationMs,_that.width,_that.height,_that.size,_that.mime,_that.sourceJson);case MessageContent_Redacted() when redacted != null:
return redacted();case MessageContent_UnableToDecrypt() when unableToDecrypt != null:
return unableToDecrypt();case MessageContent_Unsupported() when unsupported != null:
return unsupported(_that.kind);case _:
  return null;

}
}

}

/// @nodoc


class MessageContent_Text extends MessageContent {
  const MessageContent_Text({required this.body, this.html}): super._();
  

 final  String body;
 final  String? html;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$MessageContent_TextCopyWith<MessageContent_Text> get copyWith => _$MessageContent_TextCopyWithImpl<MessageContent_Text>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is MessageContent_Text&&(identical(other.body, body) || other.body == body)&&(identical(other.html, html) || other.html == html));
}


@override
int get hashCode => Object.hash(runtimeType,body,html);

@override
String toString() {
  return 'MessageContent.text(body: $body, html: $html)';
}


}

/// @nodoc
abstract mixin class $MessageContent_TextCopyWith<$Res> implements $MessageContentCopyWith<$Res> {
  factory $MessageContent_TextCopyWith(MessageContent_Text value, $Res Function(MessageContent_Text) _then) = _$MessageContent_TextCopyWithImpl;
@useResult
$Res call({
 String body, String? html
});




}
/// @nodoc
class _$MessageContent_TextCopyWithImpl<$Res>
    implements $MessageContent_TextCopyWith<$Res> {
  _$MessageContent_TextCopyWithImpl(this._self, this._then);

  final MessageContent_Text _self;
  final $Res Function(MessageContent_Text) _then;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? body = null,Object? html = freezed,}) {
  return _then(MessageContent_Text(
body: null == body ? _self.body : body // ignore: cast_nullable_to_non_nullable
as String,html: freezed == html ? _self.html : html // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class MessageContent_Emote extends MessageContent {
  const MessageContent_Emote({required this.body}): super._();
  

 final  String body;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$MessageContent_EmoteCopyWith<MessageContent_Emote> get copyWith => _$MessageContent_EmoteCopyWithImpl<MessageContent_Emote>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is MessageContent_Emote&&(identical(other.body, body) || other.body == body));
}


@override
int get hashCode => Object.hash(runtimeType,body);

@override
String toString() {
  return 'MessageContent.emote(body: $body)';
}


}

/// @nodoc
abstract mixin class $MessageContent_EmoteCopyWith<$Res> implements $MessageContentCopyWith<$Res> {
  factory $MessageContent_EmoteCopyWith(MessageContent_Emote value, $Res Function(MessageContent_Emote) _then) = _$MessageContent_EmoteCopyWithImpl;
@useResult
$Res call({
 String body
});




}
/// @nodoc
class _$MessageContent_EmoteCopyWithImpl<$Res>
    implements $MessageContent_EmoteCopyWith<$Res> {
  _$MessageContent_EmoteCopyWithImpl(this._self, this._then);

  final MessageContent_Emote _self;
  final $Res Function(MessageContent_Emote) _then;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? body = null,}) {
  return _then(MessageContent_Emote(
body: null == body ? _self.body : body // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class MessageContent_Image extends MessageContent {
  const MessageContent_Image({required this.name, this.caption, required this.mxcOrSourceJson, this.width, this.height, this.size}): super._();
  

 final  String name;
 final  String? caption;
 final  String mxcOrSourceJson;
 final  int? width;
 final  int? height;
 final  BigInt? size;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$MessageContent_ImageCopyWith<MessageContent_Image> get copyWith => _$MessageContent_ImageCopyWithImpl<MessageContent_Image>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is MessageContent_Image&&(identical(other.name, name) || other.name == name)&&(identical(other.caption, caption) || other.caption == caption)&&(identical(other.mxcOrSourceJson, mxcOrSourceJson) || other.mxcOrSourceJson == mxcOrSourceJson)&&(identical(other.width, width) || other.width == width)&&(identical(other.height, height) || other.height == height)&&(identical(other.size, size) || other.size == size));
}


@override
int get hashCode => Object.hash(runtimeType,name,caption,mxcOrSourceJson,width,height,size);

@override
String toString() {
  return 'MessageContent.image(name: $name, caption: $caption, mxcOrSourceJson: $mxcOrSourceJson, width: $width, height: $height, size: $size)';
}


}

/// @nodoc
abstract mixin class $MessageContent_ImageCopyWith<$Res> implements $MessageContentCopyWith<$Res> {
  factory $MessageContent_ImageCopyWith(MessageContent_Image value, $Res Function(MessageContent_Image) _then) = _$MessageContent_ImageCopyWithImpl;
@useResult
$Res call({
 String name, String? caption, String mxcOrSourceJson, int? width, int? height, BigInt? size
});




}
/// @nodoc
class _$MessageContent_ImageCopyWithImpl<$Res>
    implements $MessageContent_ImageCopyWith<$Res> {
  _$MessageContent_ImageCopyWithImpl(this._self, this._then);

  final MessageContent_Image _self;
  final $Res Function(MessageContent_Image) _then;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? name = null,Object? caption = freezed,Object? mxcOrSourceJson = null,Object? width = freezed,Object? height = freezed,Object? size = freezed,}) {
  return _then(MessageContent_Image(
name: null == name ? _self.name : name // ignore: cast_nullable_to_non_nullable
as String,caption: freezed == caption ? _self.caption : caption // ignore: cast_nullable_to_non_nullable
as String?,mxcOrSourceJson: null == mxcOrSourceJson ? _self.mxcOrSourceJson : mxcOrSourceJson // ignore: cast_nullable_to_non_nullable
as String,width: freezed == width ? _self.width : width // ignore: cast_nullable_to_non_nullable
as int?,height: freezed == height ? _self.height : height // ignore: cast_nullable_to_non_nullable
as int?,size: freezed == size ? _self.size : size // ignore: cast_nullable_to_non_nullable
as BigInt?,
  ));
}


}

/// @nodoc


class MessageContent_File extends MessageContent {
  const MessageContent_File({required this.name, this.caption, this.mime, this.size, required this.sourceJson}): super._();
  

 final  String name;
 final  String? caption;
 final  String? mime;
 final  BigInt? size;
 final  String sourceJson;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$MessageContent_FileCopyWith<MessageContent_File> get copyWith => _$MessageContent_FileCopyWithImpl<MessageContent_File>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is MessageContent_File&&(identical(other.name, name) || other.name == name)&&(identical(other.caption, caption) || other.caption == caption)&&(identical(other.mime, mime) || other.mime == mime)&&(identical(other.size, size) || other.size == size)&&(identical(other.sourceJson, sourceJson) || other.sourceJson == sourceJson));
}


@override
int get hashCode => Object.hash(runtimeType,name,caption,mime,size,sourceJson);

@override
String toString() {
  return 'MessageContent.file(name: $name, caption: $caption, mime: $mime, size: $size, sourceJson: $sourceJson)';
}


}

/// @nodoc
abstract mixin class $MessageContent_FileCopyWith<$Res> implements $MessageContentCopyWith<$Res> {
  factory $MessageContent_FileCopyWith(MessageContent_File value, $Res Function(MessageContent_File) _then) = _$MessageContent_FileCopyWithImpl;
@useResult
$Res call({
 String name, String? caption, String? mime, BigInt? size, String sourceJson
});




}
/// @nodoc
class _$MessageContent_FileCopyWithImpl<$Res>
    implements $MessageContent_FileCopyWith<$Res> {
  _$MessageContent_FileCopyWithImpl(this._self, this._then);

  final MessageContent_File _self;
  final $Res Function(MessageContent_File) _then;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? name = null,Object? caption = freezed,Object? mime = freezed,Object? size = freezed,Object? sourceJson = null,}) {
  return _then(MessageContent_File(
name: null == name ? _self.name : name // ignore: cast_nullable_to_non_nullable
as String,caption: freezed == caption ? _self.caption : caption // ignore: cast_nullable_to_non_nullable
as String?,mime: freezed == mime ? _self.mime : mime // ignore: cast_nullable_to_non_nullable
as String?,size: freezed == size ? _self.size : size // ignore: cast_nullable_to_non_nullable
as BigInt?,sourceJson: null == sourceJson ? _self.sourceJson : sourceJson // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class MessageContent_Voice extends MessageContent {
  const MessageContent_Voice({required this.durationMs, required this.waveform, required this.isVoiceMessage, required this.name, required this.sourceJson, this.mime}): super._();
  

 final  BigInt durationMs;
 final  Uint16List waveform;
 final  bool isVoiceMessage;
 final  String name;
 final  String sourceJson;
 final  String? mime;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$MessageContent_VoiceCopyWith<MessageContent_Voice> get copyWith => _$MessageContent_VoiceCopyWithImpl<MessageContent_Voice>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is MessageContent_Voice&&(identical(other.durationMs, durationMs) || other.durationMs == durationMs)&&const DeepCollectionEquality().equals(other.waveform, waveform)&&(identical(other.isVoiceMessage, isVoiceMessage) || other.isVoiceMessage == isVoiceMessage)&&(identical(other.name, name) || other.name == name)&&(identical(other.sourceJson, sourceJson) || other.sourceJson == sourceJson)&&(identical(other.mime, mime) || other.mime == mime));
}


@override
int get hashCode => Object.hash(runtimeType,durationMs,const DeepCollectionEquality().hash(waveform),isVoiceMessage,name,sourceJson,mime);

@override
String toString() {
  return 'MessageContent.voice(durationMs: $durationMs, waveform: $waveform, isVoiceMessage: $isVoiceMessage, name: $name, sourceJson: $sourceJson, mime: $mime)';
}


}

/// @nodoc
abstract mixin class $MessageContent_VoiceCopyWith<$Res> implements $MessageContentCopyWith<$Res> {
  factory $MessageContent_VoiceCopyWith(MessageContent_Voice value, $Res Function(MessageContent_Voice) _then) = _$MessageContent_VoiceCopyWithImpl;
@useResult
$Res call({
 BigInt durationMs, Uint16List waveform, bool isVoiceMessage, String name, String sourceJson, String? mime
});




}
/// @nodoc
class _$MessageContent_VoiceCopyWithImpl<$Res>
    implements $MessageContent_VoiceCopyWith<$Res> {
  _$MessageContent_VoiceCopyWithImpl(this._self, this._then);

  final MessageContent_Voice _self;
  final $Res Function(MessageContent_Voice) _then;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? durationMs = null,Object? waveform = null,Object? isVoiceMessage = null,Object? name = null,Object? sourceJson = null,Object? mime = freezed,}) {
  return _then(MessageContent_Voice(
durationMs: null == durationMs ? _self.durationMs : durationMs // ignore: cast_nullable_to_non_nullable
as BigInt,waveform: null == waveform ? _self.waveform : waveform // ignore: cast_nullable_to_non_nullable
as Uint16List,isVoiceMessage: null == isVoiceMessage ? _self.isVoiceMessage : isVoiceMessage // ignore: cast_nullable_to_non_nullable
as bool,name: null == name ? _self.name : name // ignore: cast_nullable_to_non_nullable
as String,sourceJson: null == sourceJson ? _self.sourceJson : sourceJson // ignore: cast_nullable_to_non_nullable
as String,mime: freezed == mime ? _self.mime : mime // ignore: cast_nullable_to_non_nullable
as String?,
  ));
}


}

/// @nodoc


class MessageContent_Video extends MessageContent {
  const MessageContent_Video({required this.name, this.caption, this.durationMs, this.width, this.height, this.size, this.mime, required this.sourceJson}): super._();
  

 final  String name;
 final  String? caption;
 final  BigInt? durationMs;
 final  int? width;
 final  int? height;
 final  BigInt? size;
 final  String? mime;
 final  String sourceJson;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$MessageContent_VideoCopyWith<MessageContent_Video> get copyWith => _$MessageContent_VideoCopyWithImpl<MessageContent_Video>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is MessageContent_Video&&(identical(other.name, name) || other.name == name)&&(identical(other.caption, caption) || other.caption == caption)&&(identical(other.durationMs, durationMs) || other.durationMs == durationMs)&&(identical(other.width, width) || other.width == width)&&(identical(other.height, height) || other.height == height)&&(identical(other.size, size) || other.size == size)&&(identical(other.mime, mime) || other.mime == mime)&&(identical(other.sourceJson, sourceJson) || other.sourceJson == sourceJson));
}


@override
int get hashCode => Object.hash(runtimeType,name,caption,durationMs,width,height,size,mime,sourceJson);

@override
String toString() {
  return 'MessageContent.video(name: $name, caption: $caption, durationMs: $durationMs, width: $width, height: $height, size: $size, mime: $mime, sourceJson: $sourceJson)';
}


}

/// @nodoc
abstract mixin class $MessageContent_VideoCopyWith<$Res> implements $MessageContentCopyWith<$Res> {
  factory $MessageContent_VideoCopyWith(MessageContent_Video value, $Res Function(MessageContent_Video) _then) = _$MessageContent_VideoCopyWithImpl;
@useResult
$Res call({
 String name, String? caption, BigInt? durationMs, int? width, int? height, BigInt? size, String? mime, String sourceJson
});




}
/// @nodoc
class _$MessageContent_VideoCopyWithImpl<$Res>
    implements $MessageContent_VideoCopyWith<$Res> {
  _$MessageContent_VideoCopyWithImpl(this._self, this._then);

  final MessageContent_Video _self;
  final $Res Function(MessageContent_Video) _then;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? name = null,Object? caption = freezed,Object? durationMs = freezed,Object? width = freezed,Object? height = freezed,Object? size = freezed,Object? mime = freezed,Object? sourceJson = null,}) {
  return _then(MessageContent_Video(
name: null == name ? _self.name : name // ignore: cast_nullable_to_non_nullable
as String,caption: freezed == caption ? _self.caption : caption // ignore: cast_nullable_to_non_nullable
as String?,durationMs: freezed == durationMs ? _self.durationMs : durationMs // ignore: cast_nullable_to_non_nullable
as BigInt?,width: freezed == width ? _self.width : width // ignore: cast_nullable_to_non_nullable
as int?,height: freezed == height ? _self.height : height // ignore: cast_nullable_to_non_nullable
as int?,size: freezed == size ? _self.size : size // ignore: cast_nullable_to_non_nullable
as BigInt?,mime: freezed == mime ? _self.mime : mime // ignore: cast_nullable_to_non_nullable
as String?,sourceJson: null == sourceJson ? _self.sourceJson : sourceJson // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class MessageContent_Redacted extends MessageContent {
  const MessageContent_Redacted(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is MessageContent_Redacted);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'MessageContent.redacted()';
}


}




/// @nodoc


class MessageContent_UnableToDecrypt extends MessageContent {
  const MessageContent_UnableToDecrypt(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is MessageContent_UnableToDecrypt);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'MessageContent.unableToDecrypt()';
}


}




/// @nodoc


class MessageContent_Unsupported extends MessageContent {
  const MessageContent_Unsupported({required this.kind}): super._();
  

 final  String kind;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$MessageContent_UnsupportedCopyWith<MessageContent_Unsupported> get copyWith => _$MessageContent_UnsupportedCopyWithImpl<MessageContent_Unsupported>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is MessageContent_Unsupported&&(identical(other.kind, kind) || other.kind == kind));
}


@override
int get hashCode => Object.hash(runtimeType,kind);

@override
String toString() {
  return 'MessageContent.unsupported(kind: $kind)';
}


}

/// @nodoc
abstract mixin class $MessageContent_UnsupportedCopyWith<$Res> implements $MessageContentCopyWith<$Res> {
  factory $MessageContent_UnsupportedCopyWith(MessageContent_Unsupported value, $Res Function(MessageContent_Unsupported) _then) = _$MessageContent_UnsupportedCopyWithImpl;
@useResult
$Res call({
 String kind
});




}
/// @nodoc
class _$MessageContent_UnsupportedCopyWithImpl<$Res>
    implements $MessageContent_UnsupportedCopyWith<$Res> {
  _$MessageContent_UnsupportedCopyWithImpl(this._self, this._then);

  final MessageContent_Unsupported _self;
  final $Res Function(MessageContent_Unsupported) _then;

/// Create a copy of MessageContent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? kind = null,}) {
  return _then(MessageContent_Unsupported(
kind: null == kind ? _self.kind : kind // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc
mixin _$SendState {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SendState);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SendState()';
}


}

/// @nodoc
class $SendStateCopyWith<$Res>  {
$SendStateCopyWith(SendState _, $Res Function(SendState) __);
}


/// Adds pattern-matching-related methods to [SendState].
extension SendStatePatterns on SendState {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( SendState_Sending value)?  sending,TResult Function( SendState_Sent value)?  sent,TResult Function( SendState_Failed value)?  failed,required TResult orElse(),}){
final _that = this;
switch (_that) {
case SendState_Sending() when sending != null:
return sending(_that);case SendState_Sent() when sent != null:
return sent(_that);case SendState_Failed() when failed != null:
return failed(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( SendState_Sending value)  sending,required TResult Function( SendState_Sent value)  sent,required TResult Function( SendState_Failed value)  failed,}){
final _that = this;
switch (_that) {
case SendState_Sending():
return sending(_that);case SendState_Sent():
return sent(_that);case SendState_Failed():
return failed(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( SendState_Sending value)?  sending,TResult? Function( SendState_Sent value)?  sent,TResult? Function( SendState_Failed value)?  failed,}){
final _that = this;
switch (_that) {
case SendState_Sending() when sending != null:
return sending(_that);case SendState_Sent() when sent != null:
return sent(_that);case SendState_Failed() when failed != null:
return failed(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  sending,TResult Function()?  sent,TResult Function( String reason)?  failed,required TResult orElse(),}) {final _that = this;
switch (_that) {
case SendState_Sending() when sending != null:
return sending();case SendState_Sent() when sent != null:
return sent();case SendState_Failed() when failed != null:
return failed(_that.reason);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  sending,required TResult Function()  sent,required TResult Function( String reason)  failed,}) {final _that = this;
switch (_that) {
case SendState_Sending():
return sending();case SendState_Sent():
return sent();case SendState_Failed():
return failed(_that.reason);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  sending,TResult? Function()?  sent,TResult? Function( String reason)?  failed,}) {final _that = this;
switch (_that) {
case SendState_Sending() when sending != null:
return sending();case SendState_Sent() when sent != null:
return sent();case SendState_Failed() when failed != null:
return failed(_that.reason);case _:
  return null;

}
}

}

/// @nodoc


class SendState_Sending extends SendState {
  const SendState_Sending(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SendState_Sending);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SendState.sending()';
}


}




/// @nodoc


class SendState_Sent extends SendState {
  const SendState_Sent(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SendState_Sent);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SendState.sent()';
}


}




/// @nodoc


class SendState_Failed extends SendState {
  const SendState_Failed({required this.reason}): super._();
  

 final  String reason;

/// Create a copy of SendState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SendState_FailedCopyWith<SendState_Failed> get copyWith => _$SendState_FailedCopyWithImpl<SendState_Failed>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SendState_Failed&&(identical(other.reason, reason) || other.reason == reason));
}


@override
int get hashCode => Object.hash(runtimeType,reason);

@override
String toString() {
  return 'SendState.failed(reason: $reason)';
}


}

/// @nodoc
abstract mixin class $SendState_FailedCopyWith<$Res> implements $SendStateCopyWith<$Res> {
  factory $SendState_FailedCopyWith(SendState_Failed value, $Res Function(SendState_Failed) _then) = _$SendState_FailedCopyWithImpl;
@useResult
$Res call({
 String reason
});




}
/// @nodoc
class _$SendState_FailedCopyWithImpl<$Res>
    implements $SendState_FailedCopyWith<$Res> {
  _$SendState_FailedCopyWithImpl(this._self, this._then);

  final SendState_Failed _self;
  final $Res Function(SendState_Failed) _then;

/// Create a copy of SendState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? reason = null,}) {
  return _then(SendState_Failed(
reason: null == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc
mixin _$SyncState {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SyncState);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SyncState()';
}


}

/// @nodoc
class $SyncStateCopyWith<$Res>  {
$SyncStateCopyWith(SyncState _, $Res Function(SyncState) __);
}


/// Adds pattern-matching-related methods to [SyncState].
extension SyncStatePatterns on SyncState {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( SyncState_Idle value)?  idle,TResult Function( SyncState_Running value)?  running,TResult Function( SyncState_Offline value)?  offline,TResult Function( SyncState_Error value)?  error,required TResult orElse(),}){
final _that = this;
switch (_that) {
case SyncState_Idle() when idle != null:
return idle(_that);case SyncState_Running() when running != null:
return running(_that);case SyncState_Offline() when offline != null:
return offline(_that);case SyncState_Error() when error != null:
return error(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( SyncState_Idle value)  idle,required TResult Function( SyncState_Running value)  running,required TResult Function( SyncState_Offline value)  offline,required TResult Function( SyncState_Error value)  error,}){
final _that = this;
switch (_that) {
case SyncState_Idle():
return idle(_that);case SyncState_Running():
return running(_that);case SyncState_Offline():
return offline(_that);case SyncState_Error():
return error(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( SyncState_Idle value)?  idle,TResult? Function( SyncState_Running value)?  running,TResult? Function( SyncState_Offline value)?  offline,TResult? Function( SyncState_Error value)?  error,}){
final _that = this;
switch (_that) {
case SyncState_Idle() when idle != null:
return idle(_that);case SyncState_Running() when running != null:
return running(_that);case SyncState_Offline() when offline != null:
return offline(_that);case SyncState_Error() when error != null:
return error(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  idle,TResult Function()?  running,TResult Function()?  offline,TResult Function( String field0)?  error,required TResult orElse(),}) {final _that = this;
switch (_that) {
case SyncState_Idle() when idle != null:
return idle();case SyncState_Running() when running != null:
return running();case SyncState_Offline() when offline != null:
return offline();case SyncState_Error() when error != null:
return error(_that.field0);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  idle,required TResult Function()  running,required TResult Function()  offline,required TResult Function( String field0)  error,}) {final _that = this;
switch (_that) {
case SyncState_Idle():
return idle();case SyncState_Running():
return running();case SyncState_Offline():
return offline();case SyncState_Error():
return error(_that.field0);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  idle,TResult? Function()?  running,TResult? Function()?  offline,TResult? Function( String field0)?  error,}) {final _that = this;
switch (_that) {
case SyncState_Idle() when idle != null:
return idle();case SyncState_Running() when running != null:
return running();case SyncState_Offline() when offline != null:
return offline();case SyncState_Error() when error != null:
return error(_that.field0);case _:
  return null;

}
}

}

/// @nodoc


class SyncState_Idle extends SyncState {
  const SyncState_Idle(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SyncState_Idle);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SyncState.idle()';
}


}




/// @nodoc


class SyncState_Running extends SyncState {
  const SyncState_Running(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SyncState_Running);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SyncState.running()';
}


}




/// @nodoc


class SyncState_Offline extends SyncState {
  const SyncState_Offline(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SyncState_Offline);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'SyncState.offline()';
}


}




/// @nodoc


class SyncState_Error extends SyncState {
  const SyncState_Error(this.field0): super._();
  

 final  String field0;

/// Create a copy of SyncState
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$SyncState_ErrorCopyWith<SyncState_Error> get copyWith => _$SyncState_ErrorCopyWithImpl<SyncState_Error>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is SyncState_Error&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode => Object.hash(runtimeType,field0);

@override
String toString() {
  return 'SyncState.error(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $SyncState_ErrorCopyWith<$Res> implements $SyncStateCopyWith<$Res> {
  factory $SyncState_ErrorCopyWith(SyncState_Error value, $Res Function(SyncState_Error) _then) = _$SyncState_ErrorCopyWithImpl;
@useResult
$Res call({
 String field0
});




}
/// @nodoc
class _$SyncState_ErrorCopyWithImpl<$Res>
    implements $SyncState_ErrorCopyWith<$Res> {
  _$SyncState_ErrorCopyWithImpl(this._self, this._then);

  final SyncState_Error _self;
  final $Res Function(SyncState_Error) _then;

/// Create a copy of SyncState
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(SyncState_Error(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc
mixin _$TimelineEntry {





@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineEntry);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'TimelineEntry()';
}


}

/// @nodoc
class $TimelineEntryCopyWith<$Res>  {
$TimelineEntryCopyWith(TimelineEntry _, $Res Function(TimelineEntry) __);
}


/// Adds pattern-matching-related methods to [TimelineEntry].
extension TimelineEntryPatterns on TimelineEntry {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( TimelineEntry_Message value)?  message,TResult Function( TimelineEntry_DayDivider value)?  dayDivider,TResult Function( TimelineEntry_ReadMarker value)?  readMarker,TResult Function( TimelineEntry_Notice value)?  notice,required TResult orElse(),}){
final _that = this;
switch (_that) {
case TimelineEntry_Message() when message != null:
return message(_that);case TimelineEntry_DayDivider() when dayDivider != null:
return dayDivider(_that);case TimelineEntry_ReadMarker() when readMarker != null:
return readMarker(_that);case TimelineEntry_Notice() when notice != null:
return notice(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( TimelineEntry_Message value)  message,required TResult Function( TimelineEntry_DayDivider value)  dayDivider,required TResult Function( TimelineEntry_ReadMarker value)  readMarker,required TResult Function( TimelineEntry_Notice value)  notice,}){
final _that = this;
switch (_that) {
case TimelineEntry_Message():
return message(_that);case TimelineEntry_DayDivider():
return dayDivider(_that);case TimelineEntry_ReadMarker():
return readMarker(_that);case TimelineEntry_Notice():
return notice(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( TimelineEntry_Message value)?  message,TResult? Function( TimelineEntry_DayDivider value)?  dayDivider,TResult? Function( TimelineEntry_ReadMarker value)?  readMarker,TResult? Function( TimelineEntry_Notice value)?  notice,}){
final _that = this;
switch (_that) {
case TimelineEntry_Message() when message != null:
return message(_that);case TimelineEntry_DayDivider() when dayDivider != null:
return dayDivider(_that);case TimelineEntry_ReadMarker() when readMarker != null:
return readMarker(_that);case TimelineEntry_Notice() when notice != null:
return notice(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( MessageItem field0)?  message,TResult Function( PlatformInt64 timestampMs)?  dayDivider,TResult Function()?  readMarker,TResult Function( String id,  String text,  PlatformInt64 timestampMs)?  notice,required TResult orElse(),}) {final _that = this;
switch (_that) {
case TimelineEntry_Message() when message != null:
return message(_that.field0);case TimelineEntry_DayDivider() when dayDivider != null:
return dayDivider(_that.timestampMs);case TimelineEntry_ReadMarker() when readMarker != null:
return readMarker();case TimelineEntry_Notice() when notice != null:
return notice(_that.id,_that.text,_that.timestampMs);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( MessageItem field0)  message,required TResult Function( PlatformInt64 timestampMs)  dayDivider,required TResult Function()  readMarker,required TResult Function( String id,  String text,  PlatformInt64 timestampMs)  notice,}) {final _that = this;
switch (_that) {
case TimelineEntry_Message():
return message(_that.field0);case TimelineEntry_DayDivider():
return dayDivider(_that.timestampMs);case TimelineEntry_ReadMarker():
return readMarker();case TimelineEntry_Notice():
return notice(_that.id,_that.text,_that.timestampMs);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( MessageItem field0)?  message,TResult? Function( PlatformInt64 timestampMs)?  dayDivider,TResult? Function()?  readMarker,TResult? Function( String id,  String text,  PlatformInt64 timestampMs)?  notice,}) {final _that = this;
switch (_that) {
case TimelineEntry_Message() when message != null:
return message(_that.field0);case TimelineEntry_DayDivider() when dayDivider != null:
return dayDivider(_that.timestampMs);case TimelineEntry_ReadMarker() when readMarker != null:
return readMarker();case TimelineEntry_Notice() when notice != null:
return notice(_that.id,_that.text,_that.timestampMs);case _:
  return null;

}
}

}

/// @nodoc


class TimelineEntry_Message extends TimelineEntry {
  const TimelineEntry_Message(this.field0): super._();
  

 final  MessageItem field0;

/// Create a copy of TimelineEntry
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TimelineEntry_MessageCopyWith<TimelineEntry_Message> get copyWith => _$TimelineEntry_MessageCopyWithImpl<TimelineEntry_Message>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineEntry_Message&&(identical(other.field0, field0) || other.field0 == field0));
}


@override
int get hashCode => Object.hash(runtimeType,field0);

@override
String toString() {
  return 'TimelineEntry.message(field0: $field0)';
}


}

/// @nodoc
abstract mixin class $TimelineEntry_MessageCopyWith<$Res> implements $TimelineEntryCopyWith<$Res> {
  factory $TimelineEntry_MessageCopyWith(TimelineEntry_Message value, $Res Function(TimelineEntry_Message) _then) = _$TimelineEntry_MessageCopyWithImpl;
@useResult
$Res call({
 MessageItem field0
});




}
/// @nodoc
class _$TimelineEntry_MessageCopyWithImpl<$Res>
    implements $TimelineEntry_MessageCopyWith<$Res> {
  _$TimelineEntry_MessageCopyWithImpl(this._self, this._then);

  final TimelineEntry_Message _self;
  final $Res Function(TimelineEntry_Message) _then;

/// Create a copy of TimelineEntry
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? field0 = null,}) {
  return _then(TimelineEntry_Message(
null == field0 ? _self.field0 : field0 // ignore: cast_nullable_to_non_nullable
as MessageItem,
  ));
}


}

/// @nodoc


class TimelineEntry_DayDivider extends TimelineEntry {
  const TimelineEntry_DayDivider({required this.timestampMs}): super._();
  

 final  PlatformInt64 timestampMs;

/// Create a copy of TimelineEntry
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TimelineEntry_DayDividerCopyWith<TimelineEntry_DayDivider> get copyWith => _$TimelineEntry_DayDividerCopyWithImpl<TimelineEntry_DayDivider>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineEntry_DayDivider&&(identical(other.timestampMs, timestampMs) || other.timestampMs == timestampMs));
}


@override
int get hashCode => Object.hash(runtimeType,timestampMs);

@override
String toString() {
  return 'TimelineEntry.dayDivider(timestampMs: $timestampMs)';
}


}

/// @nodoc
abstract mixin class $TimelineEntry_DayDividerCopyWith<$Res> implements $TimelineEntryCopyWith<$Res> {
  factory $TimelineEntry_DayDividerCopyWith(TimelineEntry_DayDivider value, $Res Function(TimelineEntry_DayDivider) _then) = _$TimelineEntry_DayDividerCopyWithImpl;
@useResult
$Res call({
 PlatformInt64 timestampMs
});




}
/// @nodoc
class _$TimelineEntry_DayDividerCopyWithImpl<$Res>
    implements $TimelineEntry_DayDividerCopyWith<$Res> {
  _$TimelineEntry_DayDividerCopyWithImpl(this._self, this._then);

  final TimelineEntry_DayDivider _self;
  final $Res Function(TimelineEntry_DayDivider) _then;

/// Create a copy of TimelineEntry
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? timestampMs = null,}) {
  return _then(TimelineEntry_DayDivider(
timestampMs: null == timestampMs ? _self.timestampMs : timestampMs // ignore: cast_nullable_to_non_nullable
as PlatformInt64,
  ));
}


}

/// @nodoc


class TimelineEntry_ReadMarker extends TimelineEntry {
  const TimelineEntry_ReadMarker(): super._();
  






@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineEntry_ReadMarker);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
  return 'TimelineEntry.readMarker()';
}


}




/// @nodoc


class TimelineEntry_Notice extends TimelineEntry {
  const TimelineEntry_Notice({required this.id, required this.text, required this.timestampMs}): super._();
  

 final  String id;
 final  String text;
 final  PlatformInt64 timestampMs;

/// Create a copy of TimelineEntry
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TimelineEntry_NoticeCopyWith<TimelineEntry_Notice> get copyWith => _$TimelineEntry_NoticeCopyWithImpl<TimelineEntry_Notice>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is TimelineEntry_Notice&&(identical(other.id, id) || other.id == id)&&(identical(other.text, text) || other.text == text)&&(identical(other.timestampMs, timestampMs) || other.timestampMs == timestampMs));
}


@override
int get hashCode => Object.hash(runtimeType,id,text,timestampMs);

@override
String toString() {
  return 'TimelineEntry.notice(id: $id, text: $text, timestampMs: $timestampMs)';
}


}

/// @nodoc
abstract mixin class $TimelineEntry_NoticeCopyWith<$Res> implements $TimelineEntryCopyWith<$Res> {
  factory $TimelineEntry_NoticeCopyWith(TimelineEntry_Notice value, $Res Function(TimelineEntry_Notice) _then) = _$TimelineEntry_NoticeCopyWithImpl;
@useResult
$Res call({
 String id, String text, PlatformInt64 timestampMs
});




}
/// @nodoc
class _$TimelineEntry_NoticeCopyWithImpl<$Res>
    implements $TimelineEntry_NoticeCopyWith<$Res> {
  _$TimelineEntry_NoticeCopyWithImpl(this._self, this._then);

  final TimelineEntry_Notice _self;
  final $Res Function(TimelineEntry_Notice) _then;

/// Create a copy of TimelineEntry
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? id = null,Object? text = null,Object? timestampMs = null,}) {
  return _then(TimelineEntry_Notice(
id: null == id ? _self.id : id // ignore: cast_nullable_to_non_nullable
as String,text: null == text ? _self.text : text // ignore: cast_nullable_to_non_nullable
as String,timestampMs: null == timestampMs ? _self.timestampMs : timestampMs // ignore: cast_nullable_to_non_nullable
as PlatformInt64,
  ));
}


}

/// @nodoc
mixin _$VerificationEvent {

 String get flowId;
/// Create a copy of VerificationEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$VerificationEventCopyWith<VerificationEvent> get copyWith => _$VerificationEventCopyWithImpl<VerificationEvent>(this as VerificationEvent, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is VerificationEvent&&(identical(other.flowId, flowId) || other.flowId == flowId));
}


@override
int get hashCode => Object.hash(runtimeType,flowId);

@override
String toString() {
  return 'VerificationEvent(flowId: $flowId)';
}


}

/// @nodoc
abstract mixin class $VerificationEventCopyWith<$Res>  {
  factory $VerificationEventCopyWith(VerificationEvent value, $Res Function(VerificationEvent) _then) = _$VerificationEventCopyWithImpl;
@useResult
$Res call({
 String flowId
});




}
/// @nodoc
class _$VerificationEventCopyWithImpl<$Res>
    implements $VerificationEventCopyWith<$Res> {
  _$VerificationEventCopyWithImpl(this._self, this._then);

  final VerificationEvent _self;
  final $Res Function(VerificationEvent) _then;

/// Create a copy of VerificationEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? flowId = null,}) {
  return _then(_self.copyWith(
flowId: null == flowId ? _self.flowId : flowId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}

}


/// Adds pattern-matching-related methods to [VerificationEvent].
extension VerificationEventPatterns on VerificationEvent {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( VerificationEvent_Requested value)?  requested,TResult Function( VerificationEvent_Emojis value)?  emojis,TResult Function( VerificationEvent_Done value)?  done,TResult Function( VerificationEvent_Cancelled value)?  cancelled,required TResult orElse(),}){
final _that = this;
switch (_that) {
case VerificationEvent_Requested() when requested != null:
return requested(_that);case VerificationEvent_Emojis() when emojis != null:
return emojis(_that);case VerificationEvent_Done() when done != null:
return done(_that);case VerificationEvent_Cancelled() when cancelled != null:
return cancelled(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( VerificationEvent_Requested value)  requested,required TResult Function( VerificationEvent_Emojis value)  emojis,required TResult Function( VerificationEvent_Done value)  done,required TResult Function( VerificationEvent_Cancelled value)  cancelled,}){
final _that = this;
switch (_that) {
case VerificationEvent_Requested():
return requested(_that);case VerificationEvent_Emojis():
return emojis(_that);case VerificationEvent_Done():
return done(_that);case VerificationEvent_Cancelled():
return cancelled(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( VerificationEvent_Requested value)?  requested,TResult? Function( VerificationEvent_Emojis value)?  emojis,TResult? Function( VerificationEvent_Done value)?  done,TResult? Function( VerificationEvent_Cancelled value)?  cancelled,}){
final _that = this;
switch (_that) {
case VerificationEvent_Requested() when requested != null:
return requested(_that);case VerificationEvent_Emojis() when emojis != null:
return emojis(_that);case VerificationEvent_Done() when done != null:
return done(_that);case VerificationEvent_Cancelled() when cancelled != null:
return cancelled(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( String flowId,  String fromDevice)?  requested,TResult Function( String flowId,  List<VerificationEmoji> emojis)?  emojis,TResult Function( String flowId)?  done,TResult Function( String flowId,  String reason)?  cancelled,required TResult orElse(),}) {final _that = this;
switch (_that) {
case VerificationEvent_Requested() when requested != null:
return requested(_that.flowId,_that.fromDevice);case VerificationEvent_Emojis() when emojis != null:
return emojis(_that.flowId,_that.emojis);case VerificationEvent_Done() when done != null:
return done(_that.flowId);case VerificationEvent_Cancelled() when cancelled != null:
return cancelled(_that.flowId,_that.reason);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( String flowId,  String fromDevice)  requested,required TResult Function( String flowId,  List<VerificationEmoji> emojis)  emojis,required TResult Function( String flowId)  done,required TResult Function( String flowId,  String reason)  cancelled,}) {final _that = this;
switch (_that) {
case VerificationEvent_Requested():
return requested(_that.flowId,_that.fromDevice);case VerificationEvent_Emojis():
return emojis(_that.flowId,_that.emojis);case VerificationEvent_Done():
return done(_that.flowId);case VerificationEvent_Cancelled():
return cancelled(_that.flowId,_that.reason);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( String flowId,  String fromDevice)?  requested,TResult? Function( String flowId,  List<VerificationEmoji> emojis)?  emojis,TResult? Function( String flowId)?  done,TResult? Function( String flowId,  String reason)?  cancelled,}) {final _that = this;
switch (_that) {
case VerificationEvent_Requested() when requested != null:
return requested(_that.flowId,_that.fromDevice);case VerificationEvent_Emojis() when emojis != null:
return emojis(_that.flowId,_that.emojis);case VerificationEvent_Done() when done != null:
return done(_that.flowId);case VerificationEvent_Cancelled() when cancelled != null:
return cancelled(_that.flowId,_that.reason);case _:
  return null;

}
}

}

/// @nodoc


class VerificationEvent_Requested extends VerificationEvent {
  const VerificationEvent_Requested({required this.flowId, required this.fromDevice}): super._();
  

@override final  String flowId;
 final  String fromDevice;

/// Create a copy of VerificationEvent
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$VerificationEvent_RequestedCopyWith<VerificationEvent_Requested> get copyWith => _$VerificationEvent_RequestedCopyWithImpl<VerificationEvent_Requested>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is VerificationEvent_Requested&&(identical(other.flowId, flowId) || other.flowId == flowId)&&(identical(other.fromDevice, fromDevice) || other.fromDevice == fromDevice));
}


@override
int get hashCode => Object.hash(runtimeType,flowId,fromDevice);

@override
String toString() {
  return 'VerificationEvent.requested(flowId: $flowId, fromDevice: $fromDevice)';
}


}

/// @nodoc
abstract mixin class $VerificationEvent_RequestedCopyWith<$Res> implements $VerificationEventCopyWith<$Res> {
  factory $VerificationEvent_RequestedCopyWith(VerificationEvent_Requested value, $Res Function(VerificationEvent_Requested) _then) = _$VerificationEvent_RequestedCopyWithImpl;
@override @useResult
$Res call({
 String flowId, String fromDevice
});




}
/// @nodoc
class _$VerificationEvent_RequestedCopyWithImpl<$Res>
    implements $VerificationEvent_RequestedCopyWith<$Res> {
  _$VerificationEvent_RequestedCopyWithImpl(this._self, this._then);

  final VerificationEvent_Requested _self;
  final $Res Function(VerificationEvent_Requested) _then;

/// Create a copy of VerificationEvent
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? flowId = null,Object? fromDevice = null,}) {
  return _then(VerificationEvent_Requested(
flowId: null == flowId ? _self.flowId : flowId // ignore: cast_nullable_to_non_nullable
as String,fromDevice: null == fromDevice ? _self.fromDevice : fromDevice // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class VerificationEvent_Emojis extends VerificationEvent {
  const VerificationEvent_Emojis({required this.flowId, required final  List<VerificationEmoji> emojis}): _emojis = emojis,super._();
  

@override final  String flowId;
 final  List<VerificationEmoji> _emojis;
 List<VerificationEmoji> get emojis {
  if (_emojis is EqualUnmodifiableListView) return _emojis;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_emojis);
}


/// Create a copy of VerificationEvent
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$VerificationEvent_EmojisCopyWith<VerificationEvent_Emojis> get copyWith => _$VerificationEvent_EmojisCopyWithImpl<VerificationEvent_Emojis>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is VerificationEvent_Emojis&&(identical(other.flowId, flowId) || other.flowId == flowId)&&const DeepCollectionEquality().equals(other._emojis, _emojis));
}


@override
int get hashCode => Object.hash(runtimeType,flowId,const DeepCollectionEquality().hash(_emojis));

@override
String toString() {
  return 'VerificationEvent.emojis(flowId: $flowId, emojis: $emojis)';
}


}

/// @nodoc
abstract mixin class $VerificationEvent_EmojisCopyWith<$Res> implements $VerificationEventCopyWith<$Res> {
  factory $VerificationEvent_EmojisCopyWith(VerificationEvent_Emojis value, $Res Function(VerificationEvent_Emojis) _then) = _$VerificationEvent_EmojisCopyWithImpl;
@override @useResult
$Res call({
 String flowId, List<VerificationEmoji> emojis
});




}
/// @nodoc
class _$VerificationEvent_EmojisCopyWithImpl<$Res>
    implements $VerificationEvent_EmojisCopyWith<$Res> {
  _$VerificationEvent_EmojisCopyWithImpl(this._self, this._then);

  final VerificationEvent_Emojis _self;
  final $Res Function(VerificationEvent_Emojis) _then;

/// Create a copy of VerificationEvent
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? flowId = null,Object? emojis = null,}) {
  return _then(VerificationEvent_Emojis(
flowId: null == flowId ? _self.flowId : flowId // ignore: cast_nullable_to_non_nullable
as String,emojis: null == emojis ? _self._emojis : emojis // ignore: cast_nullable_to_non_nullable
as List<VerificationEmoji>,
  ));
}


}

/// @nodoc


class VerificationEvent_Done extends VerificationEvent {
  const VerificationEvent_Done({required this.flowId}): super._();
  

@override final  String flowId;

/// Create a copy of VerificationEvent
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$VerificationEvent_DoneCopyWith<VerificationEvent_Done> get copyWith => _$VerificationEvent_DoneCopyWithImpl<VerificationEvent_Done>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is VerificationEvent_Done&&(identical(other.flowId, flowId) || other.flowId == flowId));
}


@override
int get hashCode => Object.hash(runtimeType,flowId);

@override
String toString() {
  return 'VerificationEvent.done(flowId: $flowId)';
}


}

/// @nodoc
abstract mixin class $VerificationEvent_DoneCopyWith<$Res> implements $VerificationEventCopyWith<$Res> {
  factory $VerificationEvent_DoneCopyWith(VerificationEvent_Done value, $Res Function(VerificationEvent_Done) _then) = _$VerificationEvent_DoneCopyWithImpl;
@override @useResult
$Res call({
 String flowId
});




}
/// @nodoc
class _$VerificationEvent_DoneCopyWithImpl<$Res>
    implements $VerificationEvent_DoneCopyWith<$Res> {
  _$VerificationEvent_DoneCopyWithImpl(this._self, this._then);

  final VerificationEvent_Done _self;
  final $Res Function(VerificationEvent_Done) _then;

/// Create a copy of VerificationEvent
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? flowId = null,}) {
  return _then(VerificationEvent_Done(
flowId: null == flowId ? _self.flowId : flowId // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class VerificationEvent_Cancelled extends VerificationEvent {
  const VerificationEvent_Cancelled({required this.flowId, required this.reason}): super._();
  

@override final  String flowId;
 final  String reason;

/// Create a copy of VerificationEvent
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$VerificationEvent_CancelledCopyWith<VerificationEvent_Cancelled> get copyWith => _$VerificationEvent_CancelledCopyWithImpl<VerificationEvent_Cancelled>(this, _$identity);



@override
bool operator ==(Object other) {
  return identical(this, other) || (other.runtimeType == runtimeType&&other is VerificationEvent_Cancelled&&(identical(other.flowId, flowId) || other.flowId == flowId)&&(identical(other.reason, reason) || other.reason == reason));
}


@override
int get hashCode => Object.hash(runtimeType,flowId,reason);

@override
String toString() {
  return 'VerificationEvent.cancelled(flowId: $flowId, reason: $reason)';
}


}

/// @nodoc
abstract mixin class $VerificationEvent_CancelledCopyWith<$Res> implements $VerificationEventCopyWith<$Res> {
  factory $VerificationEvent_CancelledCopyWith(VerificationEvent_Cancelled value, $Res Function(VerificationEvent_Cancelled) _then) = _$VerificationEvent_CancelledCopyWithImpl;
@override @useResult
$Res call({
 String flowId, String reason
});




}
/// @nodoc
class _$VerificationEvent_CancelledCopyWithImpl<$Res>
    implements $VerificationEvent_CancelledCopyWith<$Res> {
  _$VerificationEvent_CancelledCopyWithImpl(this._self, this._then);

  final VerificationEvent_Cancelled _self;
  final $Res Function(VerificationEvent_Cancelled) _then;

/// Create a copy of VerificationEvent
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? flowId = null,Object? reason = null,}) {
  return _then(VerificationEvent_Cancelled(
flowId: null == flowId ? _self.flowId : flowId // ignore: cast_nullable_to_non_nullable
as String,reason: null == reason ? _self.reason : reason // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

// dart format on
