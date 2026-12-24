# Setting Up openfeed (Australian Banks, Alpha)

[openfeed](https://openfeed.au) connects Australian bank accounts to Sure through the [Consumer Data Right](https://www.cdr.gov.au/) (CDR). You sign in to openfeed once and choose which accounts to share, from as many banks as you like. Sure can read those accounts. It cannot move money.

> [!NOTE]
> This integration is in alpha, so expect some rough edges. openfeed covers Australian banks only. If you're outside Australia, see the other provider integrations in the [onboarding guide](/docs/onboarding/guide.md).

Each household registers its own app at openfeed. The app is how openfeed identifies your copy of Sure.

## 1. Create an openfeed Account

1. Go to [openfeed.au](https://openfeed.au) and sign up.
2. Connect your banks there.

## 2. Create Keys in Sure

1. In Sure, go to **Settings > Bank sync** and open **openfeed**. Only an admin can do this.
2. Click **Create keys**.
3. Copy the text under **Public keys for your openfeed app**.

Sure keeps the matching private keys. You never need to copy those.

## 3. Register an App at openfeed

1. Go to [app.openfeed.au/registered-apps/new](https://app.openfeed.au/registered-apps/new).
2. Give the app a name you'll recognise, such as "Sure".
3. Add the scope `openfeed-au:data:banking:read`.
4. Paste the public keys you copied and save.
5. openfeed shows an **App ID** and a **Client ID**. The Client ID starts with `app-`.

## 4. Connect

1. Back in Sure, paste the **App ID** and **Client ID** into the openfeed panel and click **Save**.
2. Click **Connect to openfeed** and sign in.
3. Choose the accounts to share. openfeed then sends you back to Sure.

## 5. Link Your Accounts

1. On the **Accounts** page, find the openfeed connection and click **Set Up New Accounts**.
2. Check the type of each account. Pick **Skip this account** for any you don't want.
3. Pick the date each account's history should start from. The default is 90 days ago.
4. Click **Create Accounts**.

To link an account you already have in Sure, open that account's menu and choose **Link with provider**.

## Credits

openfeed charges in credits. The first 10 are free. A connection costs one credit when you make it and one more each month. One connection covers all the banks you share through it.

## What Is Imported

- **Transactions:** posted ones only. Pending transactions appear once the bank has posted them.
- **Balances:** read from your bank on every sync. If a bank has no live balance for an account, Sure keeps the last one.
- **Loans:** the interest rate, start date, original amount and term, when the bank gives them.

Sure keeps rereading the last week of activity on each account, counted back from its newest transaction. This catches transactions the bank posted late. If you delete a transaction from that week, the next sync can bring it back, even if the account has been quiet for months.

### Loan rates

Sure fills in a rate only when the bank reports exactly one rate with no tiers. If it reports several, you need to enter the rate yourself. A reported rate of 0 is filled in as 0%.

Banks don't all write rates the same way. Sure reads a value below 1 as a fraction, so 0.066 becomes 6.6%, and a value of 1 or more as a percentage. If your rate really is under 1%, it may come out wrong. Correct it on the loan.

On a variable loan, also correct the row under **Rate changes**, or add one dated today. Changing only the interest rate isn't enough, because the next sync would add the bank's figure as a new rate change. Once you have edited the rate changes, Sure stops adding the bank's, so enter later ones yourself.

## Troubleshooting

**The openfeed sign-in has ended**
Go to **Settings > Bank sync**, open **openfeed** and click **Reconnect to openfeed**. Your accounts and their history stay in Sure.

**Credits ran out**
The connection shows "Your openfeed credits have run out. Add more at openfeed.au to keep syncing." Syncs stop until you add credits at openfeed. You don't need to reconnect afterwards.

**A balance isn't changing**
Some banks don't give openfeed a live balance for every account. Transactions still sync.

**An account is missing, or you want to stop sharing one**
Open the openfeed panel in **Settings > Bank sync** and click **Change shared accounts**. The setup page shows a newly shared account at once. The list you get when adding or linking an account can take up to five minutes to show it.

If you skipped the account during setup, add it with **New account** on the Accounts page, or use **Link with provider** in an existing account's menu.

**Disconnecting**
On the **Accounts** page, open the openfeed connection's menu and choose **Delete connection**. The accounts and their transactions stay in Sure. This doesn't end the sharing at openfeed, so end it in your openfeed dashboard too.

**Sync errors**
Sync failures are recorded in Sure's debug log (super admin: **Settings > Debug**).
