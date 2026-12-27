import SpliitAPI
import SpliitCore
import SwiftUI

/// A group's expenses, newest first, grouped into the same date buckets the old app used so an
/// upgrading user sees a familiar list.
struct ExpenseListView: View {

    @Environment(AppModel.self) private var app

    /// The instance this group is on. Every request from this screen goes through it: a group ID
    /// only means anything to the server that issued it.
    private var client: TRPCClient { app.client(forGroup: model.groupID) }

    /// Who the person holding the phone said they are, read from the store rather than from
    /// `model.actorID`, which is set only once the group screen appears and so missed the
    /// first frame.
    private var activeParticipantID: String? {
        app.recentGroups.actorID(
            inGroup: model.groupID, participants: model.group?.participants ?? []
        )
    }
    let model: GroupDetailModel
    let onAdd: () -> Void
    let onEdit: (String) -> Void

    var body: some View {
        content
            .expenseUndoBar(model)
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoadingExpenses {
            ProgressView().controlSize(.large)
        } else if model.didFailToLoad || model.didFailToLoadExpenses {
            EmptyState(
                art: .icon("wifi.exclamationmark"),
                title: Text(errorTitle),
                description: Text(model.loadFailure ?? String(localized: "The server didn’t respond."))
            ) {
                Button("Try again") {
                    Task { await model.retry(using: client) }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(AccessibilityID.ExpenseList.retryButton)
            }
        } else if model.expenses.isEmpty {
            EmptyState(
                art: .icon("list.bullet"),
                title: Text("No expenses yet"),
                description: Text("Add the first expense and Spliit will work out who owes what.")
            ) {
                Button("Add expense", action: onAdd)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(AccessibilityID.ExpenseList.emptyAddButton)
            }
            .refreshable { await model.reloadAfterExpenseChange(using: client) }
        } else {
            list
        }
    }

    /// The group can arrive and its expenses still fail, so name whichever one is missing.
    private var errorTitle: LocalizedStringKey {
        model.didFailToLoad ? "Couldn’t load this group" : "Couldn’t load the expenses"
    }

    private var list: some View {
        List {
            if let failure = model.loadFailure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier(AccessibilityID.ExpenseList.loadFailed)
                }
            }

            ForEach(model.sections, id: \.group) { section in
                Section {
                    ForEach(section.expenses) { expense in
                        Button {
                            onEdit(expense.id)
                        } label: {
                            ExpenseRow(
                                expense: expense,
                                payerPosition: model.participantPosition(expense.paidBy.id),
                                formatter: model.moneyFormatter,
                                activeParticipantID: activeParticipantID
                            )
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                Task { await model.requestDelete(expense, using: client) }
                            }
                        }
                    }
                } header: {
                    DateBucketHeader(title: section.group.title)
                }
            }

            if model.hasMoreExpenses {
                HStack {
                    Spacer()
                    ProgressView()
                        .accessibilityLabel(Text("Loading more expenses"))
                    Spacer()
                }
                .task { await model.loadNextPage(using: client) }
            }
        }
        .refreshable { await model.reloadAfterExpenseChange(using: client) }
        // A deleted expense should leave rather than vanish. Bound to the count, so editing an
        // expense in place does not animate the whole list along with it.
        .animation(Motion.base, value: model.expenses.count)
    }
}


extension ExpenseDateGroup {
    /// Section headings, matching the wording of the React Native app.
    ///
    /// A `String` rather than a `LocalizedStringKey` so `DateBucketHeader` can hand the words
    /// themselves to VoiceOver while the capitals stay on screen — see the note there.
    var title: String {
        switch self {
        case .upcoming: String(localized: "Upcoming")
        case .thisWeek: String(localized: "This week")
        case .earlierThisMonth: String(localized: "Earlier this month")
        case .lastMonth: String(localized: "Last month")
        case .earlierThisYear: String(localized: "Earlier this year")
        case .lastYear: String(localized: "Last year")
        case .older: String(localized: "Older")
        }
    }
}
