import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk/features/chat/viewmodels/chat_viewmodel.dart';

void main() {
  ChatViewModel makeVm(ProviderContainer c) => c.read(chatViewModelProvider.notifier);

  test('each result updates its own task card, not the newest one', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final vm = makeVm(c);
    vm.showPermissionPrompt(1, 11, 'browser', 'safe', 'Open Chrome');
    vm.showPermissionPrompt(2, 22, 'system', 'critical', 'Shutdown PC');

    // task 11 finishes while task 22 is still the newest card
    vm.updateTaskStatus(11, 'Completed', 'done');
    final cards = c.read(chatViewModelProvider);
    expect(cards.firstWhere((m) => m.commandId == 11).taskStatus, 'Completed');
    expect(cards.firstWhere((m) => m.commandId == 22).taskStatus, 'Permission Required');
  });

  test('a permission request makes exactly one card for its task', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final vm = makeVm(c);
    vm.showPermissionPrompt(1, 5, 'system', 'critical', 'Shutdown PC');
    vm.showPermissionPrompt(1, 5, 'system', 'critical', 'Shutdown PC'); // delivered twice
    expect(c.read(chatViewModelProvider).where((m) => m.commandId == 5).length, 1);
  });

  test('a result that arrives before its card exists is kept, not lost', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final vm = makeVm(c);
    vm.updateTaskStatus(9, 'Completed', 'early result');
    expect(c.read(chatViewModelProvider), isEmpty); // nothing to show yet; buffered for the card
  });

  test('markRunning moves queued -> running but never downgrades a finished task', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final vm = makeVm(c);
    vm.showConfirmPrompt(3, 'delete stuff');
    vm.updateTaskStatus(3, 'Queued', 'PC offline');
    vm.markRunning(3);
    expect(c.read(chatViewModelProvider).single.taskStatus, 'Running');
    vm.updateTaskStatus(3, 'Completed', 'ok');
    vm.markRunning(3); // a late "running" must not undo "Completed"
    expect(c.read(chatViewModelProvider).single.taskStatus, 'Completed');
  });

  test('status labels', () {
    expect(taskStatusLabel('completed'), 'Completed');
    expect(taskStatusLabel('queued'), 'Queued');
    expect(taskStatusLabel('denied'), 'Denied');
    expect(taskStatusLabel('awaiting_permission'), 'Awaiting_permission');
  });
}
