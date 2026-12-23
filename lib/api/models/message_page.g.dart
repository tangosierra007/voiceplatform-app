// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'message_page.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

MessagePage _$MessagePageFromJson(Map<String, dynamic> json) => MessagePage(
  items: readEach(json['items'] as List<dynamic>, Message.fromJson),
  nextBefore: json['nextBefore'] as String?,
);

Map<String, dynamic> _$MessagePageToJson(MessagePage instance) =>
    <String, dynamic>{
      'items': instance.items.map((e) => e.toJson()).toList(),
      'nextBefore': ?instance.nextBefore,
    };
