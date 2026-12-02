import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../domain/debt_simplifier.dart';
import '../domain/models.dart';
import '../domain/money.dart';
import '../state/ledger_providers.dart';
import 'add_expense_sheet.dart';
import 'display_name_helper.dart';
import 'expense_detail_sheet.dart';
import 'settle_up_sheet.dart';

class GroupDetailScreen extends ConsumerWidget {
  const GroupDetailScreen({
    super.key,
    required this.group,
  });

  final ExpenseGroup group;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(ledgerProvider);
    final liveGroup = state.groups.firstWhere(
      (g) => g.id == group.id,
      orElse: () => group,
    );

    final groupExpenses = state.expenses
        .where((e) => e.groupId == liveGroup.id && !e.isDeleted)
        .toList()
      ..sort((a, b) => b.expenseDateMillis.compareTo(a.expenseDateMillis));

    final groupSettlements = state.settlements
        .where((s) => s.groupId == liveGroup.id && !s.isDeleted)
        .toList()
      ..sort((a, b) => b.settledAtMillis.compareTo(a.settledAtMillis));

    final transfers = liveGroup.simplifyDebts
        ? DebtSimplifier.simplify(
            expenses: groupExpenses,
            settlements: groupSettlements,
          )
        : DebtSimplifier.computeDirectPairwiseBalances(
            expenses: groupExpenses,
            settlements: groupSettlements,
          );

    return Scaffold(
      appBar: AppBar(
        title: Text(liveGroup.name),
        actions: [
          if (liveGroup.memberIds.length >= 2)
            IconButton(
              tooltip: 'Settle Up',
              icon: const Icon(Icons.handshake_outlined),
              onPressed: () {
                showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => SettleUpSheet(group: liveGroup),
                );
              },
            ),
          IconButton(
            tooltip: 'Invite Member via Google Drive',
            icon: const Icon(Icons.person_add_outlined),
            onPressed: () => _showInviteDialog(context, ref, liveGroup),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () {
          showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            builder: (_) => AddExpenseSheet(group: liveGroup),
          );
        },
        icon: const Icon(Icons.add),
        label: const Text('Add Expense'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          liveGroup.simplifyDebts
                              ? 'Simplified Settlement Plan'
                              : 'Direct Pairwise Balances',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      Chip(
                        label: Text(
                          liveGroup.simplifyDebts ? 'Simplified' : 'Direct',
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (transfers.isEmpty)
                    const Text('All settled up in this group!')
                  else
                    for (final t in transfers)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.swap_horiz),
                        title: Text(
                          '${DisplayNameHelper.resolveFromState(t.fromUserId, state)} → ${DisplayNameHelper.resolveFromState(t.toUserId, state)}',
                        ),
                        trailing: FilledButton.tonal(
                          onPressed: () {
                            showModalBottomSheet<void>(
                              context: context,
                              isScrollControlled: true,
                              builder: (_) => SettleUpSheet(
                                group: liveGroup,
                                initialFromUserId: t.fromUserId,
                                initialToUserId: t.toUserId,
                                initialAmountMinor: t.amountMinor,
                                initialCurrency: t.currency,
                              ),
                            );
                          },
                          child: Text(
                            'Settle ${Money(minorUnits: t.amountMinor, currency: t.currency).format()}',
                          ),
                        ),
                      ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Expenses (${groupExpenses.length})',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          if (groupExpenses.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Center(
                  child: Text('No expenses yet. Tap Add Expense to begin.'),
                ),
              ),
            )
          else
            for (final exp in groupExpenses)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: CircleAvatar(
                    child: Text(DisplayNameHelper.initialOf(exp.category)),
                  ),
                  title: Text(exp.title),
                  subtitle: Text(
                    'Paid by ${exp.payers.map((p) => DisplayNameHelper.resolveFromState(p.userId, state)).join(', ')} • ${exp.splitMode.name}',
                  ),
                  trailing: Text(
                    Money(minorUnits: exp.amountMinor, currency: exp.currency)
                        .format(),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  onTap: () {
                    showModalBottomSheet<void>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => ExpenseDetailSheet(
                        group: liveGroup,
                        expense: exp,
                      ),
                    );
                  },
                ),
              ),
          const SizedBox(height: 16),
          Text(
            'Settlement History (${groupSettlements.length})',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          if (groupSettlements.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Center(
                  child: Text('No settlements recorded yet.'),
                ),
              ),
            )
          else
            for (final settlement in groupSettlements)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: const CircleAvatar(
                    child: Icon(Icons.handshake_outlined),
                  ),
                  title: Text(
                    '${DisplayNameHelper.resolveFromState(settlement.fromUserId, state)} paid ${DisplayNameHelper.resolveFromState(settlement.toUserId, state)}',
                  ),
                  subtitle: Text(
                    [
                      settlement.method,
                      DateFormat.yMMMd().format(
                        DateTime.fromMillisecondsSinceEpoch(
                          settlement.settledAtMillis,
                        ).toLocal(),
                      ),
                      if (settlement.note != null &&
                          settlement.note!.trim().isNotEmpty)
                        settlement.note!.trim(),
                    ].join(' • '),
                  ),
                  trailing: Text(
                    Money(
                      minorUnits: settlement.amountMinor,
                      currency: settlement.currency,
                    ).format(),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  onTap: () => _confirmDeleteSettlement(
                    context,
                    ref,
                    state,
                    settlement,
                  ),
                ),
              ),
        ],
      ),
    );
  }

  Future<void> _confirmDeleteSettlement(
    BuildContext context,
    WidgetRef ref,
    LedgerState state,
    Settlement settlement,
  ) async {
    final fromName =
        DisplayNameHelper.resolveFromState(settlement.fromUserId, state);
    final toName =
        DisplayNameHelper.resolveFromState(settlement.toUserId, state);
    final amountText = Money(
      minorUnits: settlement.amountMinor,
      currency: settlement.currency,
    ).format();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Settlement?'),
        content: Text(
          'Remove settlement of $amountText from $fromName to $toName?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true || !context.mounted) return;

    await ref.read(ledgerProvider.notifier).deleteSettlement(settlement);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Settlement deleted')),
      );
    }
  }

  Future<void> _showInviteDialog(
    BuildContext context,
    WidgetRef ref,
    ExpenseGroup liveGroup,
  ) async {
    final emailCtrl = TextEditingController();
    String? errorText;
    String? inviteLink;
    var submitting = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Invite Member'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: emailCtrl,
                  enabled: inviteLink == null && !submitting,
                  keyboardType: TextInputType.emailAddress,
                  decoration: InputDecoration(
                    labelText: 'Member Google Email',
                    hintText: 'friend@gmail.com',
                    errorText: errorText,
                  ),
                ),
                if (inviteLink != null) ...[
                  const SizedBox(height: 12),
                  const Text(
                    'Share this invite link so they can authorize the Drive folder:',
                  ),
                  const SizedBox(height: 6),
                  SelectableText(
                    inviteLink!,
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Close'),
            ),
            if (inviteLink != null)
              FilledButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: inviteLink!));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Invite link copied')),
                    );
                  }
                },
                icon: const Icon(Icons.copy),
                label: const Text('Copy Invite Link'),
              )
            else
              FilledButton(
                onPressed: submitting
                    ? null
                    : () async {
                        final normalized = emailCtrl.text.trim().toLowerCase();
                        if (!DisplayNameHelper.isValidEmail(normalized)) {
                          setDialogState(() {
                            errorText = 'Enter a valid email address.';
                          });
                          return;
                        }
                        setDialogState(() {
                          errorText = null;
                          submitting = true;
                        });
                        try {
                          final link = await ref
                              .read(ledgerProvider.notifier)
                              .inviteMember(
                                group: liveGroup,
                                email: normalized,
                              );
                          if (!ctx.mounted) return;
                          if (link.isNotEmpty) {
                            setDialogState(() {
                              inviteLink = link;
                              submitting = false;
                            });
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Invited $normalized'),
                                ),
                              );
                            }
                          } else {
                            Navigator.of(ctx).pop();
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Added $normalized locally. Drive invite will sync when online.',
                                  ),
                                ),
                              );
                            }
                          }
                        } catch (e) {
                          if (ctx.mounted) {
                            setDialogState(() {
                              submitting = false;
                              errorText = e.toString();
                            });
                          }
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Invite failed: $e')),
                            );
                          }
                        }
                      },
                child: Text(submitting ? 'Inviting...' : 'Invite'),
              ),
          ],
        ),
      ),
    );
    emailCtrl.dispose();
  }
}
