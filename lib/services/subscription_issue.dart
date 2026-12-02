/// Only locally authored messages belong here. The UI persists and displays
/// them; raw response bodies, exception sources and subscription URLs do not.
class SubscriptionIssue extends FormatException {
  const SubscriptionIssue(super.message);
}
