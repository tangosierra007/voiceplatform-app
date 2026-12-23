// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'colleagues.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

Colleagues _$ColleaguesFromJson(Map<String, dynamic> json) => Colleagues(
  total: (json['total'] as num).toInt(),
  freeNow: (json['freeNow'] as num).toInt(),
  items: readEach(json['items'] as List<dynamic>, Colleague.fromJson),
  desks: readEachIfSent(json['desks'] as List<dynamic>?, Desk.fromJson),
  desksFree: (json['desksFree'] as num?)?.toInt(),
);

Map<String, dynamic> _$ColleaguesToJson(Colleagues instance) =>
    <String, dynamic>{
      'total': instance.total,
      'freeNow': instance.freeNow,
      'items': instance.items.map((e) => e.toJson()).toList(),
      'desks': ?instance.desks?.map((e) => e.toJson()).toList(),
      'desksFree': ?instance.desksFree,
    };
