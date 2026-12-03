enum SplitMode {
  equal,
  exact,
  percentage,
  shares,
  adjustment,
}

enum GroupCategory {
  trip,
  home,
  couple,
  friends,
  other,
}

enum SyncOpType {
  upsertGroup,
  upsertExpense,
  deleteExpense,
  upsertSettlement,
  deleteSettlement,
}

class AppUser {
  const AppUser({
    required this.id,
    required this.email,
    required this.displayName,
    this.avatarUrl,
    this.defaultCurrency = 'USD',
  });

  final String id;
  final String email;
  final String displayName;
  final String? avatarUrl;
  final String defaultCurrency;

  Map<String, dynamic> toJson() => {
        'id': id,
        'email': email,
        'displayName': displayName,
        'avatarUrl': avatarUrl,
        'defaultCurrency': defaultCurrency,
      };

  factory AppUser.fromJson(Map<String, dynamic> json) => AppUser(
        id: json['id'] as String,
        email: json['email'] as String,
        displayName: json['displayName'] as String,
        avatarUrl: json['avatarUrl'] as String?,
        defaultCurrency: (json['defaultCurrency'] as String?) ?? 'USD',
      );
}

class ExpenseGroup {
  const ExpenseGroup({
    required this.id,
    required this.name,
    required this.category,
    required this.defaultCurrency,
    required this.memberIds,
    required this.createdAtMillis,
    required this.hlcTimestamp,
    this.driveFolderId,
    this.simplifyDebts = true,
    this.isDirect = false,
  });

  final String id;
  final String name;
  final GroupCategory category;
  final String defaultCurrency;
  final List<String> memberIds;
  final int createdAtMillis;
  final String hlcTimestamp;
  final String? driveFolderId;
  final bool simplifyDebts;
  final bool isDirect;

  ExpenseGroup copyWith({
    String? name,
    GroupCategory? category,
    String? defaultCurrency,
    List<String>? memberIds,
    String? hlcTimestamp,
    String? driveFolderId,
    bool clearDriveFolderId = false,
    bool? simplifyDebts,
    bool? isDirect,
  }) {
    return ExpenseGroup(
      id: id,
      name: name ?? this.name,
      category: category ?? this.category,
      defaultCurrency: defaultCurrency ?? this.defaultCurrency,
      memberIds: memberIds ?? this.memberIds,
      createdAtMillis: createdAtMillis,
      hlcTimestamp: hlcTimestamp ?? this.hlcTimestamp,
      driveFolderId:
          clearDriveFolderId ? null : (driveFolderId ?? this.driveFolderId),
      simplifyDebts: simplifyDebts ?? this.simplifyDebts,
      isDirect: isDirect ?? this.isDirect,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'category': category.name,
        'defaultCurrency': defaultCurrency,
        'memberIds': memberIds,
        'createdAtMillis': createdAtMillis,
        'hlcTimestamp': hlcTimestamp,
        'driveFolderId': driveFolderId,
        'simplifyDebts': simplifyDebts,
        'isDirect': isDirect,
      };

  factory ExpenseGroup.fromJson(Map<String, dynamic> json) => ExpenseGroup(
        id: json['id'] as String,
        name: json['name'] as String,
        category: GroupCategory.values.byName(
          (json['category'] as String?) ?? 'other',
        ),
        defaultCurrency: (json['defaultCurrency'] as String?) ?? 'USD',
        memberIds: List<String>.from(json['memberIds'] as List<dynamic>),
        createdAtMillis: json['createdAtMillis'] as int,
        hlcTimestamp: json['hlcTimestamp'] as String,
        driveFolderId: json['driveFolderId'] as String?,
        simplifyDebts: (json['simplifyDebts'] as bool?) ?? true,
        isDirect: (json['isDirect'] as bool?) ?? false,
      );
}

class ExpensePayer {
  const ExpensePayer({
    required this.userId,
    required this.paidMinor,
  });

  final String userId;
  final int paidMinor;

  Map<String, dynamic> toJson() => {
        'userId': userId,
        'paidMinor': paidMinor,
      };

  factory ExpensePayer.fromJson(Map<String, dynamic> json) => ExpensePayer(
        userId: json['userId'] as String,
        paidMinor: json['paidMinor'] as int,
      );
}

class ExpenseSplit {
  const ExpenseSplit({
    required this.userId,
    required this.owedMinor,
    this.shareValue = 1.0,
  });

  final String userId;
  final int owedMinor;

  /// Original input weight (e.g., percentage 40.0, shares 2.0, or adjustment minor units).
  final double shareValue;

  Map<String, dynamic> toJson() => {
        'userId': userId,
        'owedMinor': owedMinor,
        'shareValue': shareValue,
      };

  factory ExpenseSplit.fromJson(Map<String, dynamic> json) => ExpenseSplit(
        userId: json['userId'] as String,
        owedMinor: json['owedMinor'] as int,
        shareValue: (json['shareValue'] as num?)?.toDouble() ?? 1.0,
      );
}

class ItemizedReceiptLine {
  const ItemizedReceiptLine({
    required this.id,
    required this.name,
    required this.amountMinor,
    this.assignedMemberIds = const [],
  });

  final String id;
  final String name;
  final int amountMinor;
  final List<String> assignedMemberIds;

  ItemizedReceiptLine copyWith({
    String? id,
    String? name,
    int? amountMinor,
    List<String>? assignedMemberIds,
  }) {
    return ItemizedReceiptLine(
      id: id ?? this.id,
      name: name ?? this.name,
      amountMinor: amountMinor ?? this.amountMinor,
      assignedMemberIds: assignedMemberIds ?? this.assignedMemberIds,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'amountMinor': amountMinor,
        'assignedMemberIds': assignedMemberIds,
      };

  factory ItemizedReceiptLine.fromJson(Map<String, dynamic> json) =>
      ItemizedReceiptLine(
        id: json['id'] as String,
        name: json['name'] as String,
        amountMinor: json['amountMinor'] as int,
        assignedMemberIds: List<String>.from(
          (json['assignedMemberIds'] as List<dynamic>?) ?? const [],
        ),
      );
}

class ItemizedReceiptPayload {
  const ItemizedReceiptPayload({
    this.items = const [],
    this.taxMinor = 0,
    this.tipMinor = 0,
    this.discountMinor = 0,
    this.splitExtrasProportionally = true,
  });

  final List<ItemizedReceiptLine> items;
  final int taxMinor;
  final int tipMinor;
  final int discountMinor;
  final bool splitExtrasProportionally;

  ItemizedReceiptPayload copyWith({
    List<ItemizedReceiptLine>? items,
    int? taxMinor,
    int? tipMinor,
    int? discountMinor,
    bool? splitExtrasProportionally,
  }) {
    return ItemizedReceiptPayload(
      items: items ?? this.items,
      taxMinor: taxMinor ?? this.taxMinor,
      tipMinor: tipMinor ?? this.tipMinor,
      discountMinor: discountMinor ?? this.discountMinor,
      splitExtrasProportionally:
          splitExtrasProportionally ?? this.splitExtrasProportionally,
    );
  }

  Map<String, dynamic> toJson() => {
        'items': items.map((item) => item.toJson()).toList(),
        'taxMinor': taxMinor,
        'tipMinor': tipMinor,
        'discountMinor': discountMinor,
        'splitExtrasProportionally': splitExtrasProportionally,
      };

  factory ItemizedReceiptPayload.fromJson(Map<String, dynamic> json) {
    final rawItems = (json['items'] as List<dynamic>?) ?? const [];
    return ItemizedReceiptPayload(
      items: rawItems
          .map(
            (e) => ItemizedReceiptLine.fromJson(
              e is Map<String, dynamic>
                  ? e
                  : Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
      taxMinor: (json['taxMinor'] as int?) ?? 0,
      tipMinor: (json['tipMinor'] as int?) ?? 0,
      discountMinor: (json['discountMinor'] as int?) ?? 0,
      splitExtrasProportionally:
          (json['splitExtrasProportionally'] as bool?) ?? true,
    );
  }
}

class Expense {
  const Expense({
    required this.id,
    required this.groupId,
    required this.title,
    required this.amountMinor,
    required this.currency,
    required this.category,
    required this.expenseDateMillis,
    required this.splitMode,
    required this.payers,
    required this.splits,
    required this.updatedBy,
    required this.hlcTimestamp,
    this.notes,
    this.receiptDriveFileId,
    this.isDeleted = false,
    this.fxBaseCurrency,
    this.fxQuoteCurrency,
    this.fxRateMicros,
    this.fxRateDate,
    this.receiptLocalId,
    this.itemizedPayload,
    this.recurringRuleId,
  });

  final String id;
  final String groupId;
  final String title;
  final int amountMinor;
  final String currency;
  final String category;
  final int expenseDateMillis;
  final SplitMode splitMode;
  final List<ExpensePayer> payers;
  final List<ExpenseSplit> splits;
  final String updatedBy;
  final String hlcTimestamp;
  final String? notes;
  final String? receiptDriveFileId;
  final bool isDeleted;
  final String? fxBaseCurrency;
  final String? fxQuoteCurrency;
  final int? fxRateMicros;
  final String? fxRateDate;
  final String? receiptLocalId;
  final ItemizedReceiptPayload? itemizedPayload;
  final String? recurringRuleId;

  bool get hasReceipt =>
      (receiptLocalId != null && receiptLocalId!.trim().isNotEmpty) ||
      (receiptDriveFileId != null && receiptDriveFileId!.trim().isNotEmpty);

  bool get hasPhase2Fields =>
      fxBaseCurrency != null ||
      fxQuoteCurrency != null ||
      fxRateMicros != null ||
      fxRateDate != null ||
      receiptLocalId != null ||
      itemizedPayload != null ||
      recurringRuleId != null;

  Expense copyWith({
    String? id,
    String? groupId,
    String? title,
    int? amountMinor,
    String? currency,
    String? category,
    int? expenseDateMillis,
    SplitMode? splitMode,
    List<ExpensePayer>? payers,
    List<ExpenseSplit>? splits,
    String? updatedBy,
    String? hlcTimestamp,
    String? notes,
    bool clearNotes = false,
    String? receiptDriveFileId,
    bool clearReceiptDriveFileId = false,
    bool? isDeleted,
    String? fxBaseCurrency,
    bool clearFxBaseCurrency = false,
    String? fxQuoteCurrency,
    bool clearFxQuoteCurrency = false,
    int? fxRateMicros,
    bool clearFxRateMicros = false,
    String? fxRateDate,
    bool clearFxRateDate = false,
    bool clearFxSnapshot = false,
    String? receiptLocalId,
    bool clearReceiptLocalId = false,
    ItemizedReceiptPayload? itemizedPayload,
    bool clearItemizedPayload = false,
    String? recurringRuleId,
    bool clearRecurringRuleId = false,
  }) {
    return Expense(
      id: id ?? this.id,
      groupId: groupId ?? this.groupId,
      title: title ?? this.title,
      amountMinor: amountMinor ?? this.amountMinor,
      currency: currency ?? this.currency,
      category: category ?? this.category,
      expenseDateMillis: expenseDateMillis ?? this.expenseDateMillis,
      splitMode: splitMode ?? this.splitMode,
      payers: payers ?? this.payers,
      splits: splits ?? this.splits,
      updatedBy: updatedBy ?? this.updatedBy,
      hlcTimestamp: hlcTimestamp ?? this.hlcTimestamp,
      notes: clearNotes ? null : (notes ?? this.notes),
      receiptDriveFileId: clearReceiptDriveFileId
          ? null
          : (receiptDriveFileId ?? this.receiptDriveFileId),
      isDeleted: isDeleted ?? this.isDeleted,
      fxBaseCurrency: (clearFxSnapshot || clearFxBaseCurrency)
          ? null
          : (fxBaseCurrency ?? this.fxBaseCurrency),
      fxQuoteCurrency: (clearFxSnapshot || clearFxQuoteCurrency)
          ? null
          : (fxQuoteCurrency ?? this.fxQuoteCurrency),
      fxRateMicros: (clearFxSnapshot || clearFxRateMicros)
          ? null
          : (fxRateMicros ?? this.fxRateMicros),
      fxRateDate: (clearFxSnapshot || clearFxRateDate)
          ? null
          : (fxRateDate ?? this.fxRateDate),
      receiptLocalId:
          clearReceiptLocalId ? null : (receiptLocalId ?? this.receiptLocalId),
      itemizedPayload: clearItemizedPayload
          ? null
          : (itemizedPayload ?? this.itemizedPayload),
      recurringRuleId: clearRecurringRuleId
          ? null
          : (recurringRuleId ?? this.recurringRuleId),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'groupId': groupId,
        'title': title,
        'amountMinor': amountMinor,
        'currency': currency,
        'category': category,
        'expenseDateMillis': expenseDateMillis,
        'splitMode': splitMode.name,
        'payers': payers.map((p) => p.toJson()).toList(),
        'splits': splits.map((s) => s.toJson()).toList(),
        'updatedBy': updatedBy,
        'hlcTimestamp': hlcTimestamp,
        'notes': notes,
        'receiptDriveFileId': receiptDriveFileId,
        'isDeleted': isDeleted,
        'fxBaseCurrency': fxBaseCurrency,
        'fxQuoteCurrency': fxQuoteCurrency,
        'fxRateMicros': fxRateMicros,
        'fxRateDate': fxRateDate,
        'receiptLocalId': receiptLocalId,
        'itemizedPayload': itemizedPayload?.toJson(),
        'recurringRuleId': recurringRuleId,
      };

  factory Expense.fromJson(Map<String, dynamic> json) {
    final rawItemized = json['itemizedPayload'];
    ItemizedReceiptPayload? parsedItemized;
    if (rawItemized is Map<String, dynamic>) {
      parsedItemized = ItemizedReceiptPayload.fromJson(rawItemized);
    } else if (rawItemized is Map) {
      parsedItemized = ItemizedReceiptPayload.fromJson(
        Map<String, dynamic>.from(rawItemized),
      );
    }

    return Expense(
      id: json['id'] as String,
      groupId: json['groupId'] as String,
      title: json['title'] as String,
      amountMinor: json['amountMinor'] as int,
      currency: json['currency'] as String,
      category: (json['category'] as String?) ?? 'General',
      expenseDateMillis: json['expenseDateMillis'] as int,
      splitMode: SplitMode.values.byName(json['splitMode'] as String),
      payers: (json['payers'] as List<dynamic>)
          .map((e) => ExpensePayer.fromJson(e as Map<String, dynamic>))
          .toList(),
      splits: (json['splits'] as List<dynamic>)
          .map((e) => ExpenseSplit.fromJson(e as Map<String, dynamic>))
          .toList(),
      updatedBy: json['updatedBy'] as String,
      hlcTimestamp: json['hlcTimestamp'] as String,
      notes: json['notes'] as String?,
      receiptDriveFileId: json['receiptDriveFileId'] as String?,
      isDeleted: (json['isDeleted'] as bool?) ?? false,
      fxBaseCurrency: json['fxBaseCurrency'] as String?,
      fxQuoteCurrency: json['fxQuoteCurrency'] as String?,
      fxRateMicros: json['fxRateMicros'] as int?,
      fxRateDate: json['fxRateDate'] as String?,
      receiptLocalId: json['receiptLocalId'] as String?,
      itemizedPayload: parsedItemized,
      recurringRuleId: json['recurringRuleId'] as String?,
    );
  }
}

class Settlement {
  const Settlement({
    required this.id,
    required this.groupId,
    required this.fromUserId,
    required this.toUserId,
    required this.amountMinor,
    required this.currency,
    required this.settledAtMillis,
    required this.updatedBy,
    required this.hlcTimestamp,
    this.method = 'Cash',
    this.note,
    this.isDeleted = false,
  });

  final String id;
  final String groupId;
  final String fromUserId;
  final String toUserId;
  final int amountMinor;
  final String currency;
  final int settledAtMillis;
  final String updatedBy;
  final String hlcTimestamp;
  final String method;
  final String? note;
  final bool isDeleted;

  Settlement copyWith({
    String? id,
    String? groupId,
    String? fromUserId,
    String? toUserId,
    int? amountMinor,
    String? currency,
    int? settledAtMillis,
    String? updatedBy,
    String? hlcTimestamp,
    String? method,
    String? note,
    bool clearNote = false,
    bool? isDeleted,
  }) {
    return Settlement(
      id: id ?? this.id,
      groupId: groupId ?? this.groupId,
      fromUserId: fromUserId ?? this.fromUserId,
      toUserId: toUserId ?? this.toUserId,
      amountMinor: amountMinor ?? this.amountMinor,
      currency: currency ?? this.currency,
      settledAtMillis: settledAtMillis ?? this.settledAtMillis,
      updatedBy: updatedBy ?? this.updatedBy,
      hlcTimestamp: hlcTimestamp ?? this.hlcTimestamp,
      method: method ?? this.method,
      note: clearNote ? null : (note ?? this.note),
      isDeleted: isDeleted ?? this.isDeleted,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'groupId': groupId,
        'fromUserId': fromUserId,
        'toUserId': toUserId,
        'amountMinor': amountMinor,
        'currency': currency,
        'settledAtMillis': settledAtMillis,
        'updatedBy': updatedBy,
        'hlcTimestamp': hlcTimestamp,
        'method': method,
        'note': note,
        'isDeleted': isDeleted,
      };

  factory Settlement.fromJson(Map<String, dynamic> json) => Settlement(
        id: json['id'] as String,
        groupId: json['groupId'] as String,
        fromUserId: json['fromUserId'] as String,
        toUserId: json['toUserId'] as String,
        amountMinor: json['amountMinor'] as int,
        currency: json['currency'] as String,
        settledAtMillis: json['settledAtMillis'] as int,
        updatedBy: json['updatedBy'] as String,
        hlcTimestamp: json['hlcTimestamp'] as String,
        method: (json['method'] as String?) ?? 'Cash',
        note: json['note'] as String?,
        isDeleted: (json['isDeleted'] as bool?) ?? false,
      );
}

class SyncOperation {
  static const int minSupportedSchemaVersion = 1;
  static const int maxSupportedSchemaVersion = 2;

  const SyncOperation({
    this.schemaVersion = 1,
    required this.opId,
    required this.groupId,
    required this.authorId,
    this.authorDisplayName,
    required this.hlcTimestamp,
    required this.type,
    required this.payload,
  });

  final int schemaVersion;
  final String opId;
  final String groupId;
  final String authorId;
  final String? authorDisplayName;
  final String hlcTimestamp;
  final SyncOpType type;
  final Map<String, dynamic> payload;

  bool get isSupportedSchemaVersion =>
      schemaVersion >= minSupportedSchemaVersion &&
      schemaVersion <= maxSupportedSchemaVersion;

  static int schemaVersionForExpense(Expense expense) =>
      expense.hasPhase2Fields ? 2 : 1;

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'opId': opId,
        'groupId': groupId,
        'authorId': authorId,
        if (authorDisplayName != null) 'authorDisplayName': authorDisplayName,
        'hlcTimestamp': hlcTimestamp,
        'type': type.name,
        'payload': payload,
      };

  factory SyncOperation.fromJson(Map<String, dynamic> json) {
    final rawVersion = json['schemaVersion'];
    final int schemaVersion;
    if (rawVersion == null) {
      schemaVersion = 1;
    } else if (rawVersion is int) {
      schemaVersion = rawVersion;
    } else {
      throw FormatException('Invalid schemaVersion: $rawVersion');
    }

    return SyncOperation(
      schemaVersion: schemaVersion,
      opId: json['opId'] as String,
      groupId: json['groupId'] as String,
      authorId: json['authorId'] as String,
      authorDisplayName: json['authorDisplayName'] as String?,
      hlcTimestamp: json['hlcTimestamp'] as String,
      type: SyncOpType.values.byName(json['type'] as String),
      payload: Map<String, dynamic>.from(json['payload'] as Map),
    );
  }
}
