// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'recording_page.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

RecordingPage _$RecordingPageFromJson(Map<String, dynamic> json) =>
    RecordingPage(
      items: readEach(json['items'] as List<dynamic>, Recording.fromJson),
      nextBefore: json['nextBefore'] as String?,
    );

Map<String, dynamic> _$RecordingPageToJson(RecordingPage instance) =>
    <String, dynamic>{
      'items': instance.items.map((e) => e.toJson()).toList(),
      'nextBefore': ?instance.nextBefore,
    };
